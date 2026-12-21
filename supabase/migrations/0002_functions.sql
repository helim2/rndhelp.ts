-- 설명회 관리 시스템 - 규칙 함수(RPC)
-- 모든 변경 함수는 전역 advisory lock 으로 직렬화합니다. (신청 규모가 작아 충분하며,
-- 정원·번호 발급·휴대폰 중복 검사가 서로 어긋날 수 없게 하기 위함)

-- ───────── 공통 도우미 ─────────
create or replace function norm_phone(p text) returns text
language sql immutable as $$
  select case when d ~ '^10\d{8}$' then '0' || d else d end
  from (select regexp_replace(coalesce(p, ''), '\D', '', 'g') as d) t
$$;

create or replace function res(ok boolean, code text, msg text, data jsonb default null)
returns jsonb language sql immutable as $$
  select jsonb_build_object('success', ok, 'code', code, 'message', msg, 'data', data)
$$;

create or replace function jwt_claim(k text) returns text
language sql stable as $$
  select nullif((nullif(current_setting('request.jwt.claims', true), '')::jsonb) ->> k, '')
$$;

create or replace function is_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from staff where user_id = nullif(jwt_claim('sub'), '')::uuid and role = 'admin')
$$;
create or replace function is_staff() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from staff where user_id = nullif(jwt_claim('sub'), '')::uuid)
$$;
create or replace function actor() returns text
language sql stable as $$ select coalesce(jwt_claim('email'), 'system') $$;

create or replace function setting(k text) returns text
language sql stable security definer set search_path = public as $$
  select value from settings where key = k
$$;

-- 온라인 취소 기한: 행사일(KST) 4일 전 00:00 직전 (= 5일 전 23:59:59.999까지)
create or replace function cancel_deadline(event_at timestamptz) returns timestamptz
language sql immutable as $$
  select ((((event_at at time zone 'Asia/Seoul')::date - 4)::timestamp) at time zone 'Asia/Seoul')
$$;

create or replace function lock_all() returns void
language sql as $$ select pg_advisory_xact_lock(7001) $$;

create or replace function log_audit(target text, act text, b text, a text, note text default '')
returns void language sql as $$
  insert into audit_log(target_id, action, before, after, actor, note) values (target, act, b, a, actor(), note)
$$;

-- 회차별 현재 상태 (외부 공개 안 함)
create or replace view v_session_state as
select s.*,
  (select count(*) from registrations r where r.session_id = s.id and r.status = 'CONFIRMED')::int as confirmed,
  (select count(*) from waitlist w where w.session_id = s.id and w.status = 'WAITING')::int as queue,
  (select count(*) from waitlist_offers o where o.session_id = s.id and o.status = 'OFFERED')::int as held,
  (s.status = 'OPEN' and now() < s.event_at and now() >= s.accept_from and now() <= s.accept_until) as accept,
  (s.status = 'OPEN' and now() < s.event_at and now() >= s.accept_from
     and now() <= coalesce(s.waitlist_close_at, s.accept_until)) as wl_accept,
  (s.status = 'OPEN' and now() < s.event_at) as approve
from sessions s;

create or replace function next_reg_id(sid text) returns text
language plpgsql as $$
declare n int;
begin
  insert into reg_counters(session_id, last_seq) values (sid, 1)
  on conflict (session_id) do update set last_seq = reg_counters.last_seq + 1
  returning last_seq into n;
  return setting('reg_prefix') || '_' || sid || '_' || lpad(n::text, 3, '0');
end $$;

create or replace function phone_in_use(ph text, except_wait text default null) returns text
language sql stable as $$
  select case
    when exists (select 1 from registrations where phone = ph and status = 'CONFIRMED') then 'REG'
    when exists (select 1 from walkins where phone = ph and status = 'CONFIRMED') then 'WALKIN'
    when exists (select 1 from waitlist where phone = ph and status = 'WAITING' and id is distinct from except_wait) then 'WAIT'
  end
$$;

-- ───────── 공개: 회차 목록 ─────────
create or replace function public_sessions() returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(x order by x->>'eventAt'), '[]'::jsonb) from (
    select jsonb_build_object(
      'sessionId', v.id, 'sessionName', v.name, 'eventAt', v.event_at, 'location', v.location,
      'capacity', v.capacity, 'confirmed', v.confirmed, 'remaining', greatest(v.capacity - v.confirmed, 0),
      'waitlistCount', v.queue, 'waitlistLimit', v.waitlist_limit,
      'status', case when v.queue > 0 and v.accept then 'WAITLIST_PRIORITY'
                     when not v.accept then 'CLOSED'
                     when v.confirmed >= v.capacity then 'FULL' else 'OPEN' end,
      'isOpen', v.accept and v.confirmed < v.capacity and v.queue = 0,
      'canWaitlist', v.waitlist_limit > 0 and v.wl_accept and (v.confirmed >= v.capacity or v.queue > 0)
                     and v.queue < v.waitlist_limit
    ) as x from v_session_state v
  ) q
$$;

-- ───────── 공개: 과제번호 조회 ─────────
create or replace function check_project(p_project text) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare k text := upper(btrim(coalesce(p_project, ''))); orgs jsonb; ags text[];
begin
  if k = '' or length(k) > 100 or k like '=%' then return res(false, 'INVALID_INPUT', '과제번호를 확인해 주세요.'); end if;
  if not exists (select 1 from projects where upper(btrim(project_no)) = k and enabled) then
    return res(true, 'SUCCESS', '신청 가능한 과제번호가 아닙니다.', jsonb_build_object('projectId', p_project, 'eligible', false));
  end if;
  select coalesce(jsonb_agg(org_name order by org_name), '[]'), array_agg(distinct agency)
    into orgs, ags from project_orgs where upper(btrim(project_no)) = k;
  if jsonb_array_length(orgs) = 0 then
    return res(true, 'NO_ORGANIZATIONS', '해당 과제의 연구개발기관 목록이 없습니다. 관리자에게 문의해 주세요.',
      jsonb_build_object('projectId', p_project, 'eligible', false, 'organizations', '[]'::jsonb));
  end if;
  if array_length(ags, 1) <> 1 then
    return res(false, 'PROJECT_ORGANIZATION_ERROR', '기관 정보를 확인할 수 없습니다. 관리자에게 문의해 주세요.');
  end if;
  return res(true, 'SUCCESS', '조회 완료 · 전문기관을 자동 선택했습니다. 연구개발기관을 선택해 주세요.',
    jsonb_build_object('projectId', p_project, 'eligible', true, 'organizations', orgs, 'agencyName', ags[1]));
end $$;

-- 입력 검증 공통 (일반 신청·대기 신청). 오류가 있으면 메시지를 반환.
create or replace function validate_applicant(p jsonb, out msg text, out code text)
language plpgsql stable security definer set search_path = public as $$
declare ph text := norm_phone(p->>'phone'); em text := btrim(coalesce(p->>'email', ''));
        nm text := btrim(coalesce(p->>'name', '')); org text := btrim(coalesce(p->>'organizationName', ''));
        pj text := btrim(coalesce(p->>'projectId', '')); ag text := btrim(coalesce(p->>'agencyName', ''));
        k text := upper(btrim(coalesce(p->>'projectId', '')));
begin
  if coalesce((p->>'privacyConsent')::boolean, false) is not true then
    msg := '개인정보 수집·이용 동의가 필요합니다.'; code := 'CONSENT_REQUIRED'; return; end if;
  if coalesce(p->>'sessionId', '') = '' or pj = '' or nm = '' or org = '' or ph = '' or em = '' then
    msg := '필수 항목을 모두 입력해 주세요.'; code := 'INVALID_INPUT'; return; end if;
  if not exists (select 1 from agencies where name = ag) then
    msg := '전문기관을 목록에서 선택해 주세요.'; code := 'INVALID_AGENCY'; return; end if;
  if ph !~ '^010\d{8}$' then msg := '휴대폰번호를 010-1234-5678 형식으로 입력해 주세요.'; code := 'INVALID_PHONE'; return; end if;
  if length(em) > 254 or em !~ '^[^\s@]+@[^\s@]+\.[^\s@]+$' then
    msg := '올바른 이메일 주소를 입력해 주세요.'; code := 'INVALID_EMAIL'; return; end if;
  if length(nm) > 50 or length(org) > 100 or length(pj) > 100 then
    msg := '입력값의 길이를 확인해 주세요.'; code := 'INVALID_INPUT'; return; end if;
  if nm like '=%' or org like '=%' or pj like '=%' or em like '=%' then
    msg := '입력값에 허용되지 않는 문자가 있습니다.'; code := 'INVALID_INPUT'; return; end if;
  if not exists (select 1 from projects where upper(btrim(project_no)) = k and enabled) then
    msg := '신청 가능한 과제번호가 아닙니다.'; code := 'INVALID_PROJECT'; return; end if;
  if not exists (select 1 from project_orgs where upper(btrim(project_no)) = k and org_name = org and agency = ag) then
    msg := '선택한 연구개발기관·전문기관이 과제번호와 일치하지 않습니다.'; code := 'INVALID_ORGANIZATION'; return; end if;
end $$;

-- ───────── 공개: 일반 신청 ─────────
create or replace function submit_registration(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v record; ph text := norm_phone(p->>'phone'); sid text := btrim(coalesce(p->>'sessionId', ''));
        rk uuid; ex registrations; s record; rid text; used text;
begin
  select * into v from validate_applicant(p);
  if v.msg is not null then return res(false, v.code, v.msg); end if;
  begin rk := (p->>'requestKey')::uuid; exception when others then rk := null; end;
  perform lock_all();
  if rk is not null then
    select * into ex from registrations where request_key = rk;
    if found then
      return res(true, 'SUCCESS', '신청이 접수되었습니다.', jsonb_build_object('registrationId', ex.id, 'sessionId', ex.session_id));
    end if;
  end if;
  used := phone_in_use(ph);
  if used = 'REG' then return res(false, 'DUPLICATE', '이미 설명회 참석 신청을 완료하셨습니다.');
  elsif used = 'WALKIN' then return res(false, 'DUPLICATE', '이미 현장접수된 휴대폰번호입니다. 관리자에게 문의해 주세요.');
  elsif used = 'WAIT' then return res(false, 'DUPLICATE', '이미 대기 신청한 휴대폰번호입니다. 내 신청 현황을 조회해 주세요.');
  end if;
  select * into s from v_session_state where id = sid;
  if not found then return res(false, 'NOT_FOUND', '선택한 회차를 찾을 수 없습니다.'); end if;
  if s.queue > 0 and s.accept then
    return res(false, 'WAITLIST_PRIORITY', '기존 대기자가 있어 일반 신청이 제한됩니다. 회차 하단에서 대기 신청 가능 여부를 확인해 주세요.');
  end if;
  if not s.accept then return res(false, 'CLOSED', '현재 신청할 수 없는 회차입니다.'); end if;
  if s.confirmed >= s.capacity then return res(false, 'FULL', '해당 회차는 신청이 마감되었습니다.'); end if;
  rid := next_reg_id(sid);
  insert into registrations(id, session_id, project_no, name, org_name, agency, phone, email, request_key)
  values (rid, sid, btrim(p->>'projectId'), btrim(p->>'name'), btrim(p->>'organizationName'),
          btrim(p->>'agencyName'), ph, btrim(p->>'email'), rk);
  insert into mail_outbox(kind, to_email, payload)
  values ('registered', btrim(p->>'email'), jsonb_build_object('registrationId', rid, 'sessionId', sid, 'name', btrim(p->>'name')));
  return res(true, 'SUCCESS', '신청이 접수되었습니다.', jsonb_build_object(
    'registrationId', rid, 'sessionId', sid, 'sessionName', s.name, 'eventAt', s.event_at, 'location', s.location,
    'name', btrim(p->>'name')));
exception when unique_violation then
  return res(false, 'DUPLICATE', '이미 신청된 정보입니다. 내 신청 현황을 조회해 주세요.');
end $$;

-- ───────── 공개: 대기 신청 ─────────
create or replace function submit_waitlist(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v record; ph text := norm_phone(p->>'phone'); sid text := btrim(coalesce(p->>'sessionId', ''));
        rk uuid; ex waitlist; s record; wid text; n int; pos int;
begin
  select * into v from validate_applicant(p);
  if v.msg is not null then return res(false, v.code, v.msg); end if;
  begin rk := (p->>'requestKey')::uuid; exception when others then rk := null; end;
  perform lock_all();
  if rk is not null then
    select * into ex from waitlist where request_key = rk;
    if found then
      select count(*) into pos from waitlist w where w.session_id = ex.session_id and w.status = 'WAITING' and w.seq <= ex.seq;
      return res(true, 'WAITLIST_SAVED', '대기 신청이 접수되었습니다. 순서가 되면 안내해 드립니다.',
        jsonb_build_object('waitlistId', ex.id, 'waitPosition', pos));
    end if;
  end if;
  if phone_in_use(ph) is not null then
    return res(false, 'DUPLICATE', '이미 신청 또는 대기 중인 휴대폰번호입니다. 내 신청 현황을 조회해 주세요.');
  end if;
  select * into s from v_session_state where id = sid;
  if not found or s.waitlist_limit = 0 or not s.wl_accept or not (s.confirmed >= s.capacity or s.queue > 0) or s.queue >= s.waitlist_limit then
    return res(false, 'WAITLIST_CLOSED', '대기 접수가 마감되었거나 일반 신청이 가능한 회차입니다. 회차 현황을 다시 확인해 주세요.');
  end if;
  select coalesce(max(seq), 0) + 1 into n from waitlist where session_id = sid;   -- 취소 포함 최대값 + 1 (재사용 없음)
  wid := 'WAIT_' || sid || '_' || lpad(n::text, 3, '0');
  insert into waitlist(id, session_id, seq, project_no, org_name, agency, name, phone, email, request_key)
  values (wid, sid, n, btrim(p->>'projectId'), btrim(p->>'organizationName'), btrim(p->>'agencyName'),
          btrim(p->>'name'), ph, btrim(p->>'email'), rk);
  insert into mail_outbox(kind, to_email, payload)
  values ('waitlist_received', btrim(p->>'email'), jsonb_build_object('waitlistId', wid, 'sessionId', sid, 'name', btrim(p->>'name')));
  select count(*) into pos from waitlist w where w.session_id = sid and w.status = 'WAITING' and w.seq <= n;
  return res(true, 'WAITLIST_SAVED', '대기 신청이 접수되었습니다. 순서가 되면 안내해 드립니다.',
    jsonb_build_object('waitlistId', wid, 'waitPosition', pos));
exception when unique_violation then
  return res(false, 'DUPLICATE', '이미 신청 또는 대기 중인 휴대폰번호입니다.');
end $$;

-- ───────── 공개: 내 신청 조회·취소 ─────────
create or replace function lookup_my(p_name text, p_phone text) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare nm text := btrim(coalesce(p_name, '')); ph text := norm_phone(p_phone); items jsonb;
begin
  if nm = '' or length(nm) > 50 or ph !~ '^010\d{8}$' then
    return res(false, 'LOOKUP_ERROR', '성명과 010으로 시작하는 휴대폰번호를 확인해 주세요.');
  end if;
  select coalesce(jsonb_agg(i order by i->>'createdAt' desc), '[]') into items from (
    select jsonb_build_object(
      'kind', 'registration', 'id', r.id, 'sessionName', s.name, 'eventAt', s.event_at, 'location', s.location,
      'status', case r.status when 'CONFIRMED' then '신청완료' else '취소완료' end,
      'canCancel', r.status = 'CONFIRMED' and now() < cancel_deadline(s.event_at),
      'cancelDeadline', cancel_deadline(s.event_at) - interval '1 second',
      'createdAt', r.created_at) as i
    from registrations r join sessions s on s.id = r.session_id where r.name = nm and r.phone = ph
    union all
    select jsonb_build_object(
      'kind', 'waitlist', 'id', w.id, 'sessionName', s.name, 'eventAt', s.event_at, 'location', s.location,
      'status', case w.status when 'WAITING' then '대기 중' else '대기취소' end,
      'waitPosition', (select count(*) from waitlist x where x.session_id = w.session_id and x.status = 'WAITING' and x.seq <= w.seq),
      'canCancel', w.status = 'WAITING' and now() < cancel_deadline(s.event_at),
      'cancelDeadline', cancel_deadline(s.event_at) - interval '1 second',
      'createdAt', w.created_at)
    from waitlist w join sessions s on s.id = w.session_id where w.name = nm and w.phone = ph and w.status <> 'APPROVED'
  ) q;
  if jsonb_array_length(items) = 0 then
    return res(false, 'NOT_FOUND', '입력한 정보와 일치하는 신청 내역이 없습니다.');
  end if;
  return res(true, 'SUCCESS', '신청 및 대기 내역을 조회했습니다.', jsonb_build_object('items', items,
    'contactPhone', setting('contact_phone'), 'contactEmail', setting('contact_email')));
end $$;

create or replace function cancel_my_registration(p_id text, p_name text, p_phone text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r registrations; s sessions;
begin
  perform lock_all();
  select * into r from registrations where id = p_id and name = btrim(coalesce(p_name, '')) and phone = norm_phone(p_phone);
  if not found then return res(false, 'CHANGED', '신청 정보가 변경되었습니다. 다시 조회해 주세요.'); end if;
  if r.status = 'CANCELED' then return res(true, 'ALREADY_CANCELED', '이미 취소된 신청입니다.'); end if;
  select * into s from sessions where id = r.session_id;
  if now() >= cancel_deadline(s.event_at) then
    return res(false, 'DEADLINE', '온라인 취소 기한이 지났습니다. 관리자에게 문의해 주세요.');
  end if;
  update registrations set status = 'CANCELED', canceled_at = now() where id = r.id;
  perform log_audit(r.id, 'SELF_CANCEL', r.session_id || ' / CONFIRMED', r.session_id || ' / CANCELED', '신청자 본인 취소');
  perform run_offers();
  return res(true, 'SUCCESS', '신청이 취소되었습니다.');
end $$;

create or replace function cancel_my_waitlist(p_id text, p_name text, p_phone text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare w waitlist; s sessions;
begin
  perform lock_all();
  select * into w from waitlist where id = p_id and name = btrim(coalesce(p_name, '')) and phone = norm_phone(p_phone);
  if not found then return res(false, 'CHANGED', '대기 정보가 변경되었습니다. 다시 조회해 주세요.'); end if;
  if w.status = 'CANCELED' then return res(true, 'ALREADY_CANCELED', '이미 취소된 대기 신청입니다.'); end if;
  if w.status = 'APPROVED' then return res(false, 'CHANGED', '이미 정식 신청으로 확정되었습니다. 다시 조회해 주세요.'); end if;
  select * into s from sessions where id = w.session_id;
  if now() >= cancel_deadline(s.event_at) then
    return res(false, 'DEADLINE', '온라인 취소 기한이 지났습니다. 관리자에게 문의해 주세요.');
  end if;
  update waitlist set status = 'CANCELED', canceled_at = now() where id = w.id;
  perform log_audit(w.id, 'WAITLIST_SELF_CANCELED', 'WAITING', 'CANCELED');
  perform run_offers();
  return res(true, 'SUCCESS', '대기 신청이 취소되었습니다.');
end $$;

-- ───────── 대기 → 정식 승인 (내부) ─────────
create or replace function approve_waitlist_internal(p_wait text, via_offer boolean) returns text
language plpgsql security definer set search_path = public as $$
declare w waitlist; s record; rid text; first_id text; others int;
begin
  select * into w from waitlist where id = p_wait for update;
  if not found or w.status <> 'WAITING' then raise exception '승인할 대기 상태가 아닙니다.'; end if;
  select * into s from v_session_state where id = w.session_id;
  if not s.approve then raise exception '운영상태 OPEN, 행사 시작 전인 회차만 승인할 수 있습니다.'; end if;
  if not via_offer then
    select id into first_id from waitlist where session_id = w.session_id and status = 'WAITING' order by seq limit 1;
    if first_id <> w.id then raise exception '이 회차의 첫 번째 대기자부터 승인해 주세요.'; end if;
  end if;
  -- 다른 대기자에게 안내 중인 자리는 건드리지 않음 (본인의 안내는 제외)
  select count(*) into others from waitlist_offers where session_id = w.session_id and status = 'OFFERED' and waitlist_id <> w.id;
  if s.confirmed + others >= s.capacity then raise exception '잔여석이 없습니다.'; end if;
  if exists (select 1 from registrations where phone = w.phone and status = 'CONFIRMED')
     or exists (select 1 from walkins where phone = w.phone and status = 'CONFIRMED') then
    raise exception '이미 활성 신청이 있습니다. 기존 신청과 대기 상태를 확인하세요.';
  end if;
  rid := next_reg_id(w.session_id);
  insert into registrations(id, session_id, project_no, name, org_name, agency, phone, email, consent, consent_at)
  values (rid, w.session_id, w.project_no, w.name, w.org_name, w.agency, w.phone, w.email, w.consent, w.consent_at);
  update waitlist set status = 'APPROVED', approved_at = now(), confirmed_reg = rid where id = w.id;
  update waitlist_offers set status = case when via_offer then 'ACCEPTED' else 'WITHDRAWN' end,
         responded_at = now(), confirmed_reg = rid,
         note = case when via_offer then note else '관리자 승인' end
   where waitlist_id = w.id and status = 'OFFERED';
  perform log_audit(w.id, 'WAITLIST_APPROVED', 'WAITING', rid);
  insert into mail_outbox(kind, to_email, payload)
  values ('promoted', w.email, jsonb_build_object('waitlistId', w.id, 'registrationId', rid, 'sessionId', w.session_id, 'name', w.name));
  return rid;
end $$;

-- ───────── 대기자 자동 제안 (pg_cron 이 10분마다 호출 / 취소 직후에도 호출) ─────────
create or replace function run_offers() returns jsonb
language plpgsql security definer set search_path = public as $$
declare o record; w waitlist; s record; q record; made int := 0; offered int := 0; expired int := 0; withdrawn int := 0;
        free int; exp timestamptz; stop_h numeric := setting('offer_stop_hours')::numeric;
        hrs numeric := setting('offer_hours')::numeric; min_m numeric := setting('offer_min_minutes')::numeric;
        max_run int := setting('offer_max_per_run')::int; tok uuid;
begin
  perform lock_all();
  -- 1) 만료·대기 취소 정리
  for o in select * from waitlist_offers where status = 'OFFERED' for update loop
    select * into w from waitlist where id = o.waitlist_id;
    if w.status <> 'WAITING' then
      update waitlist_offers set status = 'WITHDRAWN', responded_at = now(), note = '대기 취소로 자리 반환' where token = o.token;
      withdrawn := withdrawn + 1;
    elsif o.expires_at <= now() then
      update waitlist_offers set status = 'EXPIRED', responded_at = now(), note = '기한 내 무응답' where token = o.token;
      update waitlist set status = 'CANCELED', canceled_at = now() where id = w.id;
      perform log_audit(w.id, 'WAITLIST_OFFER_EXPIRED', 'WAITING', 'CANCELED');
      insert into mail_outbox(kind, to_email, payload) values ('expired', w.email, jsonb_build_object('waitlistId', w.id, 'name', w.name));
      expired := expired + 1;
    end if;
  end loop;
  -- 2) 빈자리만큼 다음 대기자에게 안내
  for s in select * from v_session_state where queue > 0 and approve order by event_at loop
    continue when stop_h > 0 and s.event_at - now() < make_interval(secs => stop_h * 3600);
    free := s.capacity - s.confirmed - s.held;
    for q in select * from waitlist w2 where w2.session_id = s.id and w2.status = 'WAITING'
             and not exists (select 1 from waitlist_offers x where x.waitlist_id = w2.id) order by w2.seq loop
      exit when free < 1 or made >= max_run;
      exp := least(now() + make_interval(secs => hrs * 3600), s.event_at - interval '1 hour');
      continue when exp <= now() + make_interval(secs => min_m * 60);
      insert into waitlist_offers(waitlist_id, session_id, expires_at) values (q.id, s.id, exp) returning token into tok;
      insert into mail_outbox(kind, to_email, payload)
      values ('offer', q.email, jsonb_build_object('token', tok, 'waitlistId', q.id, 'sessionId', s.id, 'name', q.name, 'expiresAt', exp));
      free := free - 1; made := made + 1; offered := offered + 1;
    end loop;
  end loop;
  return jsonb_build_object('offered', offered, 'expired', expired, 'withdrawn', withdrawn);
end $$;

-- ───────── 공개: 대기자 제안에 응답 (메일의 YES/NO 링크) ─────────
create or replace function respond_offer(p_token uuid, p_answer text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare o waitlist_offers; w waitlist; rid text;
begin
  if p_answer not in ('YES','NO') then return res(false, 'INVALID', '잘못된 요청입니다.'); end if;
  perform lock_all();
  select * into o from waitlist_offers where token = p_token for update;
  if not found then return res(false, 'NOT_FOUND', '유효하지 않은 안내입니다.'); end if;
  if o.status = 'ACCEPTED' then return res(true, 'ALREADY', '이미 참석 신청이 확정되었습니다.'); end if;
  if o.status = 'DECLINED' then return res(true, 'ALREADY', '이미 참석하지 않는 것으로 처리되었습니다.'); end if;
  if o.status <> 'OFFERED' or o.expires_at <= now() then
    return res(false, 'CLOSED', '응답 기한이 지났거나 이미 처리가 끝난 안내입니다. 문의가 필요하시면 관리자에게 연락해 주세요.');
  end if;
  select * into w from waitlist where id = o.waitlist_id;
  if p_answer = 'NO' then
    update waitlist_offers set status = 'DECLINED', responded_at = now() where token = o.token;
    update waitlist set status = 'CANCELED', canceled_at = now() where id = w.id;
    perform log_audit(w.id, 'WAITLIST_OFFER_DECLINED', 'WAITING', 'CANCELED');
    perform run_offers();
    return res(true, 'DECLINED', '참석하지 않는 것으로 처리되었습니다. 대기 신청이 취소되었습니다. 감사합니다.');
  end if;
  begin
    rid := approve_waitlist_internal(w.id, true);
  exception when others then
    update waitlist_offers set status = 'FAILED', responded_at = now(), note = left(sqlerrm, 100) where token = o.token;
    return res(false, 'FAILED', '확정 처리 중 문제가 발생했습니다. 관리자가 확인 후 개별 안내드리겠습니다.');
  end;
  return res(true, 'ACCEPTED', '참석 신청이 확정되었습니다. 감사합니다.', jsonb_build_object('registrationId', rid));
end $$;

-- ───────── 관리자 ─────────
create or replace function require_admin() returns void
language plpgsql stable as $$ begin if not is_admin() then raise exception 'FORBIDDEN' using errcode = '42501'; end if; end $$;
create or replace function require_staff() returns void
language plpgsql stable as $$ begin if not is_staff() then raise exception 'FORBIDDEN' using errcode = '42501'; end if; end $$;

create or replace function admin_cancel_registration(p_id text, p_reason text default '') returns jsonb
language plpgsql security definer set search_path = public as $$
declare r registrations;
begin
  perform require_admin(); perform lock_all();
  select * into r from registrations where id = p_id for update;
  if not found then return res(false, 'NOT_FOUND', '접수번호를 찾을 수 없습니다.'); end if;
  if r.status = 'CANCELED' then return res(true, 'ALREADY_CANCELED', '이미 취소된 신청입니다.'); end if;
  update registrations set status = 'CANCELED', canceled_at = now() where id = p_id;
  perform log_audit(p_id, 'ADMIN_CANCEL', r.session_id || ' / CONFIRMED', r.session_id || ' / CANCELED', p_reason);
  perform run_offers();
  return res(true, 'SUCCESS', '취소했습니다.');
end $$;

-- 회차 변경. p_force=true 이면 접수기간·운영상태·대기 우선 규칙을 무시하고 잔여석만 확인 (마감 후 이동용)
create or replace function admin_change_session(p_id text, p_new text, p_reason text default '', p_force boolean default false) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r registrations; d record;
begin
  perform require_admin(); perform lock_all();
  select * into r from registrations where id = p_id for update;
  if not found then return res(false, 'NOT_FOUND', '접수번호를 찾을 수 없습니다.'); end if;
  if r.status <> 'CONFIRMED' then return res(false, 'NOT_CONFIRMED', '신청완료 상태만 회차를 변경할 수 있습니다.'); end if;
  if r.session_id = p_new then return res(false, 'SAME', '현재와 같은 회차입니다.'); end if;
  select * into d from v_session_state where id = p_new;
  if not found then return res(false, 'NOT_FOUND', '변경할 회차를 찾을 수 없습니다.'); end if;
  if d.confirmed >= d.capacity then return res(false, 'FULL', '변경할 회차의 정원이 가득 찼습니다.'); end if;
  if not p_force and (not d.accept or d.queue > 0) then
    return res(false, 'CLOSED', '변경할 회차가 접수 중이 아니거나 대기자가 있습니다. 마감 후 이동은 강제 변경을 사용하세요.');
  end if;
  update registrations set session_id = p_new where id = p_id;       -- 접수번호는 유지
  update attendance set session_id = p_new where person_id = p_id;
  perform log_audit(p_id, 'ADMIN_CHANGE_SESSION', r.session_id, p_new, p_reason);
  perform run_offers();                                              -- 원래 회차에 자리가 생김
  return res(true, 'SUCCESS', '회차를 변경했습니다.');
end $$;

create or replace function admin_update_registration(p_id text, p_patch jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r registrations; k text; allowed text[] := array['name','org_name','agency','email','memo','project_no'];
begin
  perform require_admin(); perform lock_all();
  select * into r from registrations where id = p_id for update;
  if not found then return res(false, 'NOT_FOUND', '접수번호를 찾을 수 없습니다.'); end if;
  for k in select jsonb_object_keys(p_patch) loop
    if not k = any(allowed) then return res(false, 'INVALID_INPUT', '수정할 수 없는 항목: ' || k); end if;
  end loop;
  update registrations set
    name = coalesce(btrim(p_patch->>'name'), name), org_name = coalesce(btrim(p_patch->>'org_name'), org_name),
    agency = coalesce(btrim(p_patch->>'agency'), agency), email = coalesce(btrim(p_patch->>'email'), email),
    memo = coalesce(p_patch->>'memo', memo), project_no = coalesce(btrim(p_patch->>'project_no'), project_no)
  where id = p_id;
  perform log_audit(p_id, 'ADMIN_UPDATE', to_jsonb(r)::text, p_patch::text);
  return res(true, 'SUCCESS', '수정했습니다.');
end $$;

create or replace function admin_approve_waitlist(p_id text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare rid text;
begin
  perform require_admin(); perform lock_all();
  begin rid := approve_waitlist_internal(p_id, false);
  exception when raise_exception then return res(false, 'APPROVE_FAILED', sqlerrm); end;
  return res(true, 'SUCCESS', '승인했습니다.', jsonb_build_object('registrationId', rid));
end $$;

create or replace function admin_cancel_waitlist(p_id text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare w waitlist;
begin
  perform require_admin(); perform lock_all();
  select * into w from waitlist where id = p_id for update;
  if not found then return res(false, 'NOT_FOUND', '대기접수번호를 찾을 수 없습니다.'); end if;
  if w.status = 'APPROVED' then return res(false, 'APPROVED', '이미 정식 신청으로 승인되었습니다. 정식 신청 취소를 이용하세요.'); end if;
  if w.status = 'CANCELED' then return res(true, 'ALREADY_CANCELED', '이미 취소된 대기 신청입니다.'); end if;
  update waitlist set status = 'CANCELED', canceled_at = now() where id = p_id;
  perform log_audit(p_id, 'WAITLIST_ADMIN_CANCELED', 'WAITING', 'CANCELED');
  perform run_offers();
  return res(true, 'SUCCESS', '대기를 취소했습니다.');
end $$;

create or replace function admin_run_offers() returns jsonb
language plpgsql security definer set search_path = public as $$
begin perform require_admin(); return run_offers(); end $$;

-- ───────── 직원: 현장접수·출석 ─────────
create or replace function register_walkin(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare ph text := norm_phone(p->>'phone'); sid text := btrim(coalesce(p->>'sessionId', '')); rk uuid; ex walkins;
        nm text := btrim(coalesce(p->>'name', '')); org text := btrim(coalesce(p->>'organizationName', ''));
        ag text := btrim(coalesce(p->>'agencyName', '')); em text := btrim(coalesce(p->>'email', ''));
        used text; n int; wid text;
begin
  perform require_staff();
  if coalesce((p->>'privacyConsent')::boolean, false) is not true then
    return res(false, 'CONSENT_REQUIRED', '현장 개인정보 수집·이용 동의 확인이 필요합니다.'); end if;
  if sid = '' or nm = '' or org = '' or ph !~ '^010\d{8}$' or length(nm) > 50 or length(org) > 100 then
    return res(false, 'INVALID_INPUT', '회차·연구개발기관명·성명·휴대폰번호를 확인하세요.'); end if;
  if not exists (select 1 from agencies where name = ag) then return res(false, 'INVALID_AGENCY', '전문기관을 목록에서 선택해 주세요.'); end if;
  if em <> '' and em !~ '^[^\s@]+@[^\s@]+\.[^\s@]+$' then return res(false, 'INVALID_EMAIL', '이메일 형식을 확인하세요.'); end if;
  if not exists (select 1 from sessions where id = sid) then return res(false, 'NOT_FOUND', '선택한 회차가 없습니다.'); end if;
  begin rk := (p->>'requestKey')::uuid; exception when others then rk := null; end;
  perform lock_all();
  if rk is not null then
    select * into ex from walkins where request_key = rk;
    if found then return res(true, 'SUCCESS', '이미 등록된 요청입니다.', jsonb_build_object('walkinId', ex.id)); end if;
  end if;
  used := phone_in_use(ph);
  if used = 'REG' then return res(false, 'DUPLICATE', '이 번호로 사전 신청한 내역이 있습니다. 출석 화면에서 기존 신청자를 참석 처리하세요.');
  elsif used = 'WALKIN' then return res(false, 'DUPLICATE', '이미 현장접수된 휴대폰번호입니다.');
  elsif used = 'WAIT' then return res(false, 'DUPLICATE', '이 번호로 대기 신청한 내역이 있습니다. 대기 신청을 먼저 처리하세요.');
  end if;
  insert into walkin_counters(session_id, last_seq) values (sid, 1)
  on conflict (session_id) do update set last_seq = walkin_counters.last_seq + 1 returning last_seq into n;
  wid := 'WALKIN_' || sid || '_' || lpad(n::text, 3, '0');
  insert into walkins(id, session_id, org_name, agency, name, phone, project_no, email, consent, created_by, request_key)
  values (wid, sid, org, ag, nm, ph, btrim(coalesce(p->>'projectId', '')), em, true, actor(), rk);
  insert into attendance(person_id, person_kind, session_id, status, recorded_by) values (wid, '현장접수', sid, '참석', actor());
  perform log_audit(wid, 'WALKIN_REGISTERED', '', sid);
  return res(true, 'SUCCESS', '현장접수 및 참석 처리가 완료되었습니다.', jsonb_build_object('walkinId', wid));
exception when unique_violation then
  return res(false, 'DUPLICATE', '이미 현장접수된 휴대폰번호입니다.');
end $$;

create or replace function set_attendance(p_person text, p_status text, p_proxy_name text default null,
                                          p_proxy_phone text default null, p_note text default '') returns jsonb
language plpgsql security definer set search_path = public as $$
declare kind text; sid text; old text; pn text := nullif(btrim(coalesce(p_proxy_name, '')), '');
begin
  perform require_staff();
  if p_status not in ('참석','불참','미확인') then return res(false, 'INVALID_INPUT', '출석 상태를 확인하세요.'); end if;
  if pn is not null and p_status <> '참석' then return res(false, 'INVALID_INPUT', '대리 참석자는 참석으로만 기록할 수 있습니다.'); end if;
  perform lock_all();
  select '사전신청', session_id into kind, sid from registrations where id = p_person and status = 'CONFIRMED';
  if not found then
    select '현장접수', session_id into kind, sid from walkins where id = p_person and status = 'CONFIRMED';
  end if;
  if kind is null then return res(false, 'NOT_FOUND', '접수번호를 찾을 수 없거나 취소된 신청입니다.'); end if;
  select status into old from attendance where person_id = p_person;
  insert into attendance(person_id, person_kind, session_id, status, proxy_name, proxy_phone, note, recorded_by)
  values (p_person, kind, sid, p_status, pn, case when pn is null then null else norm_phone(p_proxy_phone) end, coalesce(p_note, ''), actor())
  on conflict (person_id) do update set status = excluded.status, proxy_name = excluded.proxy_name,
    proxy_phone = excluded.proxy_phone, note = excluded.note, recorded_at = now(), recorded_by = excluded.recorded_by,
    session_id = excluded.session_id;
  perform log_audit(p_person, 'ATTENDANCE', coalesce(old, '미확인'), p_status || coalesce(' (대리:' || pn || ')', ''));
  return res(true, 'SUCCESS', '출석을 기록했습니다.');
end $$;

-- 현장 명단: 사전신청(CONFIRMED) + 현장접수. 직원만 호출 가능.
create or replace function staff_roster(p_session text) returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform require_staff();
  return coalesce((select jsonb_agg(x order by x->>'name') from (
    select jsonb_build_object('id', r.id, 'kind', '사전신청', 'name', r.name, 'phone', r.phone, 'org', r.org_name,
      'agency', r.agency, 'project', r.project_no, 'memo', r.memo, 'status', coalesce(a.status, '미확인'),
      'proxyName', a.proxy_name, 'proxyPhone', a.proxy_phone) as x
    from registrations r left join attendance a on a.person_id = r.id
    where r.session_id = p_session and r.status = 'CONFIRMED'
    union all
    select jsonb_build_object('id', k.id, 'kind', '현장접수', 'name', k.name, 'phone', k.phone, 'org', k.org_name,
      'agency', k.agency, 'project', k.project_no, 'memo', '', 'status', coalesce(a.status, '미확인'),
      'proxyName', a.proxy_name, 'proxyPhone', a.proxy_phone)
    from walkins k left join attendance a on a.person_id = k.id
    where k.session_id = p_session and k.status = 'CONFIRMED'
  ) q), '[]'::jsonb);
end $$;

-- 관리자 현황: 회차별 집계
create or replace function admin_summary() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform require_staff();
  return coalesce((select jsonb_agg(jsonb_build_object(
    'sessionId', v.id, 'sessionName', v.name, 'eventAt', v.event_at, 'capacity', v.capacity,
    'confirmed', v.confirmed, 'queue', v.queue, 'held', v.held,
    'preAttended', (select count(*) from attendance a join registrations r on r.id = a.person_id
                    where a.session_id = v.id and a.status = '참석' and a.proxy_name is null and r.status = 'CONFIRMED'),
    'proxyAttended', (select count(*) from attendance a where a.session_id = v.id and a.status = '참석' and a.proxy_name is not null),
    'walkinAttended', (select count(*) from attendance a join walkins k on k.id = a.person_id
                       where a.session_id = v.id and a.status = '참석' and k.status = 'CONFIRMED')
  ) order by v.event_at) from v_session_state v), '[]'::jsonb);
end $$;

-- ───────── 권한 정리 ─────────
-- Supabase 는 public 스키마 객체를 anon/authenticated 에 기본 부여하므로 모두 회수한 뒤 필요한 함수만 열어 줍니다.
revoke all on all tables    in schema public from public, anon, authenticated;
revoke all on all functions in schema public from public, anon, authenticated;
alter default privileges in schema public revoke all on tables    from anon, authenticated;
alter default privileges in schema public revoke all on functions from anon, authenticated;

grant execute on function public_sessions(), check_project(text), submit_registration(jsonb), submit_waitlist(jsonb),
  lookup_my(text, text), cancel_my_registration(text, text, text), cancel_my_waitlist(text, text, text),
  respond_offer(uuid, text) to anon, authenticated;
grant execute on function register_walkin(jsonb), set_attendance(text, text, text, text, text), staff_roster(text), admin_summary(),
  admin_cancel_registration(text, text), admin_change_session(text, text, text, boolean),
  admin_update_registration(text, jsonb), admin_approve_waitlist(text), admin_cancel_waitlist(text),
  admin_run_offers() to authenticated;
-- run_offers() 는 pg_cron(postgres 권한)에서만 호출
