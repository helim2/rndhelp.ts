-- 1:1 맞춤 상담 + 현장 끝 4자리 검색
-- 상담 시간대는 '장소 + 날짜'에 열립니다. 사전신청(CONFIRMED)자의 회차 장소·행사일과 같은 시간대만 신청할 수 있습니다.

insert into settings(key, value) values
  ('consult_close_days',      '5'),   -- 상담 신청·변경·취소 마감: 행사일 N일 전 00:00 (KST)
  ('consult_max_companions',  '3')    -- 동행 인원 최대
on conflict do nothing;

create table consult_slots (
  id          bigserial primary key,
  location    text not null,
  start_at    timestamptz not null,
  end_at      timestamptz not null,
  consultants text[] not null check (cardinality(consultants) >= 1),  -- 동시에 받을 수 있는 인원 = 컨설턴트 수
  active      boolean not null default true,
  unique (location, start_at),
  check (start_at < end_at)
);

create table consult_bookings (
  id              bigserial primary key,
  slot_id         bigint not null references consult_slots(id),
  registration_id text not null references registrations(id),
  consultant      text not null,
  companions      int  not null default 0 check (companions between 0 and 10),
  question        text not null default '' check (length(question) <= 2000),
  image_path      text,
  status          text not null default 'BOOKED' check (status in ('BOOKED','CANCELED')),
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now(),
  canceled_at     timestamptz
);
create unique index consult_one_per_person on consult_bookings(registration_id) where status = 'BOOKED';
create unique index consult_one_per_consultant on consult_bookings(slot_id, consultant) where status = 'BOOKED';

alter table consult_slots    enable row level security;
alter table consult_bookings enable row level security;

-- ───────── 도우미 ─────────
create or replace function consult_close_at(event_at timestamptz) returns timestamptz
language sql stable as $$
  select ((((event_at at time zone 'Asia/Seoul')::date - setting('consult_close_days')::int)::timestamp) at time zone 'Asia/Seoul')
$$;

-- 성명 + 휴대폰으로 본인 확인 (참석 확정자만)
create or replace function consult_who(p_name text, p_phone text) returns registrations
language sql stable security definer set search_path = public as $$
  select * from registrations where status = 'CONFIRMED' and name = btrim(coalesce(p_name, '')) and phone = norm_phone(p_phone) limit 1
$$;

create or replace function consult_slot_ok(sl consult_slots, r registrations) returns boolean
language sql stable security definer set search_path = public as $$
  select sl.active and exists (select 1 from sessions s where s.id = r.session_id and s.location = sl.location
     and (s.event_at at time zone 'Asia/Seoul')::date = (sl.start_at at time zone 'Asia/Seoul')::date)
$$;

create or replace function consult_free(p_slot bigint) returns int
language sql stable security definer set search_path = public as $$
  select cardinality(consultants) - (select count(*) from consult_bookings b where b.slot_id = p_slot and b.status = 'BOOKED')::int
  from consult_slots where id = p_slot
$$;

create or replace function consult_pick(p_slot bigint) returns text
language sql stable security definer set search_path = public as $$
  select u.n from consult_slots s, unnest(s.consultants) with ordinality u(n, i)
  where s.id = p_slot and u.n not in (select consultant from consult_bookings where slot_id = p_slot and status = 'BOOKED')
  order by u.i limit 1
$$;

-- 설명회 신청이 취소되거나 다른 장소·날짜의 회차로 옮겨지면 상담도 함께 취소
create or replace function trg_reg_consult() returns trigger
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if new.status = 'CANCELED' or new.session_id is distinct from old.session_id then
    update consult_bookings b set status = 'CANCELED', canceled_at = now(), updated_at = now()
      from consult_slots sl, sessions s
     where b.registration_id = new.id and b.status = 'BOOKED' and sl.id = b.slot_id and s.id = new.session_id
       and (new.status = 'CANCELED' or sl.location <> s.location
            or (sl.start_at at time zone 'Asia/Seoul')::date <> (s.event_at at time zone 'Asia/Seoul')::date);
    get diagnostics n = row_count;
    if n > 0 then perform log_audit(new.id, 'CONSULT_AUTO_CANCEL', 'BOOKED', 'CANCELED', '설명회 신청 취소·회차 변경'); end if;
  end if;
  return new;
end $$;
create trigger registrations_consult after update of status, session_id on registrations
  for each row execute function trg_reg_consult();

-- ───────── 공개: 상담 현황 ─────────
create or replace function consult_status(p_name text, p_phone text) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare r registrations; s sessions; b consult_bookings; sl consult_slots; close_at timestamptz; slots jsonb; booking jsonb := null;
begin
  if btrim(coalesce(p_name, '')) = '' or norm_phone(p_phone) !~ '^010\d{8}$' then
    return res(false, 'INVALID_INPUT', '성명과 010으로 시작하는 휴대폰번호를 확인해 주세요.'); end if;
  r := consult_who(p_name, p_phone);
  if r.id is null then
    return res(false, 'NOT_ELIGIBLE', '참석이 확정된 설명회 신청 내역이 없습니다. 1:1 상담은 설명회 참석 확정자만 신청할 수 있습니다.'); end if;
  select * into s from sessions where id = r.session_id;
  close_at := consult_close_at(s.event_at);
  select * into b from consult_bookings where registration_id = r.id and status = 'BOOKED';
  if found then
    select * into sl from consult_slots where id = b.slot_id;
    booking := jsonb_build_object('slotId', sl.id, 'startAt', sl.start_at, 'endAt', sl.end_at, 'location', sl.location,
      'consultant', b.consultant, 'companions', b.companions, 'question', b.question, 'hasImage', b.image_path is not null);
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('slotId', x.id, 'startAt', x.start_at, 'endAt', x.end_at,
      'remaining', consult_free(x.id), 'mine', b.slot_id is not distinct from x.id) order by x.start_at), '[]') into slots
    from consult_slots x where consult_slot_ok(x, r);
  return res(true, 'SUCCESS', '', jsonb_build_object(
    'registrationId', r.id, 'name', r.name, 'sessionName', s.name, 'eventAt', s.event_at, 'location', s.location,
    'open', now() < close_at, 'closeAt', close_at - interval '1 second',
    'maxCompanions', setting('consult_max_companions')::int,
    'booking', booking, 'slots', slots,
    'contactPhone', setting('contact_phone'), 'contactEmail', setting('contact_email')));
end $$;

-- ───────── 공개: 신청·변경·취소·질문 ─────────
create or replace function consult_book(p_name text, p_phone text, p_slot bigint, p_companions int default 0) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r registrations; s sessions; sl consult_slots; who text;
begin
  perform lock_all();
  r := consult_who(p_name, p_phone);
  if r.id is null then return res(false, 'NOT_ELIGIBLE', '참석이 확정된 신청자만 상담을 신청할 수 있습니다.'); end if;
  select * into s from sessions where id = r.session_id;
  if now() >= consult_close_at(s.event_at) then return res(false, 'CLOSED', '상담 신청이 마감되었습니다.'); end if;
  if coalesce(p_companions, 0) not between 0 and setting('consult_max_companions')::int then
    return res(false, 'INVALID_INPUT', '동행 인원을 확인해 주세요.'); end if;
  if exists (select 1 from consult_bookings where registration_id = r.id and status = 'BOOKED') then
    return res(false, 'ALREADY', '이미 상담을 신청하셨습니다. 시간을 바꾸려면 변경을 이용해 주세요.'); end if;
  select * into sl from consult_slots where id = p_slot for update;
  if not found or not consult_slot_ok(sl, r) then return res(false, 'NOT_FOUND', '선택할 수 없는 시간입니다.'); end if;
  who := consult_pick(p_slot);
  if who is null then return res(false, 'FULL', '선택한 시간은 마감되었습니다. 다른 시간을 선택해 주세요.'); end if;
  insert into consult_bookings(slot_id, registration_id, consultant, companions) values (p_slot, r.id, who, coalesce(p_companions, 0));
  perform log_audit(r.id, 'CONSULT_BOOK', '', sl.start_at::text || ' / ' || who);
  return res(true, 'SUCCESS', '상담 신청이 완료되었습니다.', jsonb_build_object('startAt', sl.start_at, 'consultant', who));
end $$;

create or replace function consult_change(p_name text, p_phone text, p_slot bigint, p_companions int default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r registrations; s sessions; sl consult_slots; b consult_bookings; who text;
begin
  perform lock_all();
  r := consult_who(p_name, p_phone);
  if r.id is null then return res(false, 'NOT_ELIGIBLE', '참석이 확정된 신청자만 변경할 수 있습니다.'); end if;
  select * into s from sessions where id = r.session_id;
  if now() >= consult_close_at(s.event_at) then return res(false, 'CLOSED', '상담 변경 기한이 지났습니다. 문의처로 연락해 주세요.'); end if;
  select * into b from consult_bookings where registration_id = r.id and status = 'BOOKED' for update;
  if not found then return res(false, 'NOT_FOUND', '신청한 상담이 없습니다.'); end if;
  if p_companions is not null and p_companions not between 0 and setting('consult_max_companions')::int then
    return res(false, 'INVALID_INPUT', '동행 인원을 확인해 주세요.'); end if;
  if p_slot <> b.slot_id then
    select * into sl from consult_slots where id = p_slot for update;
    if not found or not consult_slot_ok(sl, r) then return res(false, 'NOT_FOUND', '선택할 수 없는 시간입니다.'); end if;
    who := consult_pick(p_slot);
    if who is null then return res(false, 'FULL', '선택한 시간은 마감되었습니다. 기존 상담은 그대로 유지됩니다.'); end if;
    update consult_bookings set slot_id = p_slot, consultant = who, updated_at = now() where id = b.id;
    perform log_audit(r.id, 'CONSULT_CHANGE', b.slot_id::text, p_slot::text || ' / ' || who);
  end if;
  if p_companions is not null then update consult_bookings set companions = p_companions, updated_at = now() where id = b.id; end if;
  return res(true, 'SUCCESS', '상담 신청 내용을 변경했습니다.');
end $$;

create or replace function consult_cancel(p_name text, p_phone text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r registrations; s sessions; b consult_bookings;
begin
  perform lock_all();
  r := consult_who(p_name, p_phone);
  if r.id is null then return res(false, 'NOT_ELIGIBLE', '신청 내역을 확인할 수 없습니다.'); end if;
  select * into s from sessions where id = r.session_id;
  if now() >= consult_close_at(s.event_at) then return res(false, 'CLOSED', '상담 취소 기한이 지났습니다. 문의처로 연락해 주세요.'); end if;
  update consult_bookings set status = 'CANCELED', canceled_at = now(), updated_at = now()
   where registration_id = r.id and status = 'BOOKED' returning * into b;
  if not found then return res(false, 'NOT_FOUND', '신청한 상담이 없습니다.'); end if;
  perform log_audit(r.id, 'CONSULT_CANCEL', b.slot_id::text, 'CANCELED');
  return res(true, 'SUCCESS', '상담 신청이 취소되었습니다.');
end $$;

-- 질문·이미지: 상담 시작 전까지 작성·수정 가능. 이미지는 먼저 Storage 에 올린 뒤 경로만 전달.
create or replace function consult_set_question(p_name text, p_phone text, p_question text, p_image_path text default null, p_remove_image boolean default false) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r registrations; b consult_bookings; st timestamptz;
begin
  perform lock_all();
  r := consult_who(p_name, p_phone);
  if r.id is null then return res(false, 'NOT_ELIGIBLE', '신청 내역을 확인할 수 없습니다.'); end if;
  select * into b from consult_bookings where registration_id = r.id and status = 'BOOKED' for update;
  if not found then return res(false, 'NOT_FOUND', '신청한 상담이 없습니다.'); end if;
  select start_at into st from consult_slots where id = b.slot_id;
  if now() >= st then return res(false, 'CLOSED', '상담 시작 후에는 수정할 수 없습니다.'); end if;
  if length(coalesce(p_question, '')) > 2000 then return res(false, 'INVALID_INPUT', '질문은 2000자 이내로 작성해 주세요.'); end if;
  if p_image_path is not null and p_image_path !~ '^[0-9a-f-]{36}\.(png|jpg|jpeg|webp|gif)$' then
    return res(false, 'INVALID_INPUT', '이미지 형식을 확인해 주세요.'); end if;
  update consult_bookings set question = btrim(coalesce(p_question, '')),
    image_path = case when p_remove_image then null else coalesce(p_image_path, image_path) end, updated_at = now()
   where id = b.id;
  return res(true, 'SUCCESS', '질문이 저장되었습니다.');
end $$;

-- ───────── 관리자 ─────────
create or replace function admin_consult_generate(p_location text, p_date date, p_from time, p_to time, p_minutes int,
    p_skip_from time, p_skip_to time, p_consultants text[]) returns jsonb
language plpgsql security definer set search_path = public as $$
declare t time := p_from; n int := 0; len interval := make_interval(mins => p_minutes); cnt int;
begin
  perform require_admin(); perform lock_all();
  if p_minutes < 10 or p_minutes > 240 or cardinality(p_consultants) < 1 or btrim(coalesce(p_location, '')) = '' then
    return res(false, 'INVALID_INPUT', '장소·간격·컨설턴트를 확인해 주세요.'); end if;
  while t + len <= p_to loop
    if not (p_skip_from is not null and p_skip_to is not null and t < p_skip_to and t + len > p_skip_from) then
      insert into consult_slots(location, start_at, end_at, consultants)
      values (btrim(p_location), (p_date + t)::timestamp at time zone 'Asia/Seoul', (p_date + t + len)::timestamp at time zone 'Asia/Seoul', p_consultants)
      on conflict (location, start_at) do nothing;
      get diagnostics cnt = row_count; n := n + cnt;
    end if;
    t := t + len;
  end loop;
  perform log_audit(p_location, 'CONSULT_SLOTS_GENERATED', '', p_date::text || ' x' || n);
  return res(true, 'SUCCESS', n || '개 시간대를 만들었습니다.', jsonb_build_object('count', n));
end $$;

create or replace function admin_consult_slot_update(p_id bigint, p_consultants text[], p_active boolean) returns jsonb
language plpgsql security definer set search_path = public as $$
declare used int;
begin
  perform require_admin(); perform lock_all();
  select count(*) into used from consult_bookings where slot_id = p_id and status = 'BOOKED';
  if p_consultants is not null and cardinality(p_consultants) < used then
    return res(false, 'INVALID_INPUT', '이미 신청된 인원(' || used || '명)보다 컨설턴트 수를 줄일 수 없습니다.'); end if;
  if p_consultants is not null and exists (select 1 from consult_bookings where slot_id = p_id and status = 'BOOKED' and not consultant = any(p_consultants)) then
    return res(false, 'INVALID_INPUT', '이미 배정된 컨설턴트 이름을 목록에서 뺄 수 없습니다.'); end if;
  update consult_slots set consultants = coalesce(p_consultants, consultants), active = coalesce(p_active, active) where id = p_id;
  return res(true, 'SUCCESS', '저장했습니다.');
end $$;

create or replace function admin_consult_cancel(p_booking bigint, p_reason text default '') returns jsonb
language plpgsql security definer set search_path = public as $$
declare b consult_bookings;
begin
  perform require_admin(); perform lock_all();
  update consult_bookings set status = 'CANCELED', canceled_at = now(), updated_at = now() where id = p_booking and status = 'BOOKED' returning * into b;
  if not found then return res(false, 'NOT_FOUND', '취소할 상담이 없습니다.'); end if;
  perform log_audit(b.registration_id, 'CONSULT_ADMIN_CANCEL', b.slot_id::text, 'CANCELED', p_reason);
  return res(true, 'SUCCESS', '상담을 취소했습니다.');
end $$;

create or replace function admin_consult_list() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform require_admin();
  return jsonb_build_object(
    'slots', coalesce((select jsonb_agg(to_jsonb(s) || jsonb_build_object('booked', (select count(*) from consult_bookings b where b.slot_id = s.id and b.status = 'BOOKED'))
                       order by s.start_at, s.location) from consult_slots s), '[]'),
    'bookings', coalesce((select jsonb_agg(jsonb_build_object('id', b.id, 'slotId', b.slot_id, 'startAt', sl.start_at, 'location', sl.location,
        'consultant', b.consultant, 'companions', b.companions, 'question', b.question, 'imagePath', b.image_path, 'status', b.status,
        'registrationId', r.id, 'name', r.name, 'phone', r.phone, 'org', r.org_name, 'project', r.project_no, 'createdAt', b.created_at)
        order by sl.start_at, b.consultant)
        from consult_bookings b join consult_slots sl on sl.id = b.slot_id join registrations r on r.id = b.registration_id), '[]'));
end $$;

-- ───────── 직원: 현장 끝 4자리 검색 ─────────
-- 마지막 4자리가 같은 사람이 여러 명이면 모두 돌려주고, 화면에서 이름 드롭다운으로 고릅니다.
-- p_all=true 이면 다른 회차 신청자도 함께 찾습니다(다른 회차에 신청하고 온 경우).
create or replace function staff_find(p_last4 text, p_session text, p_all boolean default false) returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform require_staff();
  if p_last4 !~ '^\d{4}$' then return '[]'::jsonb; end if;
  return coalesce((select jsonb_agg(x order by x->>'name', x->>'id') from (
    select jsonb_build_object('id', r.id, 'kind', '사전신청', 'name', r.name, 'phone', r.phone, 'org', r.org_name, 'sessionId', r.session_id,
      'sessionName', s.name, 'otherSession', r.session_id <> p_session, 'memo', r.memo, 'status', coalesce(a.status, '미확인'),
      'proxyName', a.proxy_name,
      'consultAt', (select sl.start_at from consult_bookings b join consult_slots sl on sl.id = b.slot_id where b.registration_id = r.id and b.status = 'BOOKED')) as x
    from registrations r join sessions s on s.id = r.session_id left join attendance a on a.person_id = r.id
    where r.status = 'CONFIRMED' and right(r.phone, 4) = p_last4 and (p_all or r.session_id = p_session)
    union all
    select jsonb_build_object('id', k.id, 'kind', '현장접수', 'name', k.name, 'phone', k.phone, 'org', k.org_name, 'sessionId', k.session_id,
      'sessionName', s.name, 'otherSession', k.session_id <> p_session, 'memo', '', 'status', coalesce(a.status, '미확인'),
      'proxyName', a.proxy_name, 'consultAt', null)
    from walkins k join sessions s on s.id = k.session_id left join attendance a on a.person_id = k.id
    where k.status = 'CONFIRMED' and right(k.phone, 4) = p_last4 and (p_all or k.session_id = p_session)
  ) q), '[]'::jsonb);
end $$;

-- 명단에 상담 시각 추가 (0002 의 staff_roster 교체)
create or replace function staff_roster(p_session text) returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform require_staff();
  return coalesce((select jsonb_agg(x order by x->>'name') from (
    select jsonb_build_object('id', r.id, 'kind', '사전신청', 'name', r.name, 'phone', r.phone, 'org', r.org_name,
      'agency', r.agency, 'project', r.project_no, 'memo', r.memo, 'status', coalesce(a.status, '미확인'),
      'proxyName', a.proxy_name, 'proxyPhone', a.proxy_phone,
      'consultAt', (select sl.start_at from consult_bookings b join consult_slots sl on sl.id = b.slot_id where b.registration_id = r.id and b.status = 'BOOKED')) as x
    from registrations r left join attendance a on a.person_id = r.id
    where r.session_id = p_session and r.status = 'CONFIRMED'
    union all
    select jsonb_build_object('id', k.id, 'kind', '현장접수', 'name', k.name, 'phone', k.phone, 'org', k.org_name,
      'agency', k.agency, 'project', k.project_no, 'memo', '', 'status', coalesce(a.status, '미확인'),
      'proxyName', a.proxy_name, 'proxyPhone', a.proxy_phone, 'consultAt', null)
    from walkins k left join attendance a on a.person_id = k.id
    where k.session_id = p_session and k.status = 'CONFIRMED'
  ) q), '[]'::jsonb);
end $$;

-- ───────── 권한 ─────────
revoke all on function consult_close_at(timestamptz), consult_who(text, text), consult_slot_ok(consult_slots, registrations),
  consult_free(bigint), consult_pick(bigint), trg_reg_consult(), consult_status(text, text), consult_book(text, text, bigint, int),
  consult_change(text, text, bigint, int), consult_cancel(text, text), consult_set_question(text, text, text, text, boolean),
  admin_consult_generate(text, date, time, time, int, time, time, text[]), admin_consult_slot_update(bigint, text[], boolean),
  admin_consult_cancel(bigint, text), admin_consult_list(), staff_find(text, text, boolean) from public, anon, authenticated;
revoke all on consult_slots, consult_bookings from public, anon, authenticated;
grant execute on function consult_status(text, text), consult_book(text, text, bigint, int), consult_change(text, text, bigint, int),
  consult_cancel(text, text), consult_set_question(text, text, text, text, boolean) to anon, authenticated;
grant execute on function admin_consult_generate(text, date, time, time, int, time, time, text[]),
  admin_consult_slot_update(bigint, text[], boolean), admin_consult_cancel(bigint, text), admin_consult_list(),
  staff_find(text, text, boolean) to authenticated;
-- 0003 에서 만든 관리자 함수도 anon 에 열려 있지 않도록 정리
revoke all on function admin_list(text), admin_audit(int), admin_update_session(text, jsonb) from public, anon;

-- ───────── 이미지 저장소 (Supabase Storage 가 있을 때만) ─────────
-- 비공개 버킷. 누구나 '무작위 이름의 이미지 파일'을 올릴 수는 있지만 읽을 수는 없고, 직원만 서명 링크로 볼 수 있습니다.
do $$ begin
  if to_regclass('storage.objects') is not null then
    insert into storage.buckets(id, name, public, file_size_limit, allowed_mime_types)
    values ('consult-images', 'consult-images', false, 5242880, array['image/png','image/jpeg','image/webp','image/gif'])
    on conflict (id) do nothing;
    drop policy if exists consult_images_upload on storage.objects;
    create policy consult_images_upload on storage.objects for insert to anon, authenticated
      with check (bucket_id = 'consult-images' and name ~ '^[0-9a-f-]{36}\.(png|jpg|jpeg|webp|gif)$');
    drop policy if exists consult_images_staff_read on storage.objects;
    create policy consult_images_staff_read on storage.objects for select to authenticated
      using (bucket_id = 'consult-images' and public.is_staff());
  else
    raise notice 'storage 스키마가 없어 이미지 버킷 설정을 건너뜁니다. (Supabase 에서는 자동 실행)';
  end if;
end $$;
