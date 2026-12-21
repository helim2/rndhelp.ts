-- 현장컨설팅 결과서: 컨설턴트가 질문/답변을 적고, 확정하면 신청자(수행기관)가 PDF 를 받을 수 있습니다.
create table if not exists consult_reports (
  booking_id      bigint primary key references consult_bookings(id) on delete cascade,
  project_name    text not null default '',
  consult_date    date,
  consultant_name text not null default '',
  items           jsonb not null default '[]',      -- [{"q":"질문","a":"답변"}, ...]
  status          text not null default 'DRAFT' check (status in ('DRAFT','FINAL')),
  token           uuid not null unique default gen_random_uuid(),   -- 다운로드 링크용 (추측 불가)
  finalized_at    timestamptz,
  updated_by      text,
  updated_at      timestamptz not null default now()
);
alter table consult_reports enable row level security;
revoke all on consult_reports from public, anon, authenticated;

-- 결과서에 들어가는 공통 정보 한 덩어리
create or replace function report_payload(p_booking bigint) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'bookingId', b.id, 'bookingStatus', b.status, 'imagePath', b.image_path,
    'startAt', sl.start_at, 'location', sl.location,
    'agency', r.agency, 'projectNo', r.project_no, 'org', r.org_name, 'name', r.name, 'email', r.email,
    'status', coalesce(c.status, 'NONE'), 'token', c.token, 'finalizedAt', c.finalized_at, 'updatedAt', c.updated_at,
    'projectName', coalesce(c.project_name, ''),
    'consultDate', coalesce(c.consult_date, (sl.start_at at time zone 'Asia/Seoul')::date),
    'consultantName', coalesce(nullif(c.consultant_name, ''), b.consultant),
    'items', coalesce(c.items, case when btrim(b.question) <> '' then jsonb_build_array(jsonb_build_object('q', b.question, 'a', ''))
                                    else jsonb_build_array(jsonb_build_object('q', '', 'a', '')) end))
  from consult_bookings b join consult_slots sl on sl.id = b.slot_id join registrations r on r.id = b.registration_id
  left join consult_reports c on c.booking_id = b.id
  where b.id = p_booking
$$;

-- 직원: 결과서 불러오기
create or replace function consult_report_get(p_booking bigint) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare d jsonb;
begin
  perform require_staff();
  d := report_payload(p_booking);
  if d is null then return res(false, 'NOT_FOUND', '상담 신청을 찾을 수 없습니다.'); end if;
  return res(true, 'SUCCESS', '', d);
end $$;

-- 직원: 저장 / 확정 (확정하면 신청자가 PDF 를 받을 수 있음. p_final=false 면 임시저장 또는 확정 취소)
create or replace function consult_report_save(p_booking bigint, p_project_name text, p_consult_date date, p_consultant_name text,
                                               p_items jsonb, p_final boolean) returns jsonb
language plpgsql security definer set search_path = public as $$
declare it jsonb; clean jsonb := '[]'; has_ans boolean := false; q text; a text; rid text;
begin
  perform require_staff(); perform lock_all();
  select registration_id into rid from consult_bookings where id = p_booking;
  if rid is null then return res(false, 'NOT_FOUND', '상담 신청을 찾을 수 없습니다.'); end if;
  if jsonb_typeof(coalesce(p_items, '[]')) <> 'array' or jsonb_array_length(coalesce(p_items, '[]')) > 20 then
    return res(false, 'INVALID_INPUT', '질문·답변은 20개까지 입력할 수 있습니다.'); end if;
  for it in select * from jsonb_array_elements(coalesce(p_items, '[]')) loop
    q := btrim(coalesce(it->>'q', '')); a := btrim(coalesce(it->>'a', ''));
    if length(q) > 4000 or length(a) > 8000 then return res(false, 'INVALID_INPUT', '질문은 4,000자, 답변은 8,000자까지 입력할 수 있습니다.'); end if;
    if q = '' and a = '' then continue; end if;
    if a <> '' then has_ans := true; end if;
    clean := clean || jsonb_build_array(jsonb_build_object('q', q, 'a', a));
  end loop;
  if p_final then
    if not has_ans then return res(false, 'INVALID_INPUT', '확정하려면 컨설팅 내용(답변)을 한 개 이상 입력해 주세요.'); end if;
    if btrim(coalesce(p_project_name, '')) = '' then return res(false, 'INVALID_INPUT', '확정하려면 과제명을 입력해 주세요.'); end if;
  end if;
  insert into consult_reports(booking_id, project_name, consult_date, consultant_name, items, status, finalized_at, updated_by, updated_at)
  values (p_booking, left(btrim(coalesce(p_project_name, '')), 300), p_consult_date, left(btrim(coalesce(p_consultant_name, '')), 50), clean,
          case when p_final then 'FINAL' else 'DRAFT' end, case when p_final then now() end, actor(), now())
  on conflict (booking_id) do update set project_name = excluded.project_name, consult_date = excluded.consult_date,
    consultant_name = excluded.consultant_name, items = excluded.items, status = excluded.status,
    finalized_at = case when p_final then coalesce(consult_reports.finalized_at, now()) end, updated_by = excluded.updated_by, updated_at = now();
  perform log_audit(rid, case when p_final then 'CONSULT_REPORT_FINAL' else 'CONSULT_REPORT_SAVE' end, p_booking::text, case when p_final then 'FINAL' else 'DRAFT' end, '');
  return res(true, 'SUCCESS', case when p_final then '결과서를 확정했습니다. 이제 신청자가 PDF 를 받을 수 있습니다.' else '저장했습니다.' end, report_payload(p_booking));
end $$;

-- 직원: 결과서 작성 현황 목록
create or replace function consult_report_list() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform require_staff();
  return coalesce((select jsonb_agg(jsonb_build_object('id', b.id, 'startAt', sl.start_at, 'location', sl.location, 'consultant', b.consultant,
      'name', r.name, 'org', r.org_name, 'project', r.project_no, 'bookingStatus', b.status, 'reportStatus', coalesce(c.status, 'NONE'),
      'hasQuestion', btrim(b.question) <> '') order by sl.start_at desc, b.consultant)
    from consult_bookings b join consult_slots sl on sl.id = b.slot_id join registrations r on r.id = b.registration_id
    left join consult_reports c on c.booking_id = b.id), '[]');
end $$;

-- 공개: 링크(토큰)로 확정된 결과서 받기. 휴대폰번호는 포함하지 않습니다.
create or replace function consult_report_public(p_token uuid) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare bid bigint; d jsonb;
begin
  select booking_id into bid from consult_reports where token = p_token and status = 'FINAL';
  if bid is null then return res(false, 'NOT_FOUND', '결과서를 찾을 수 없거나 아직 확정되지 않았습니다.'); end if;
  d := report_payload(bid) - 'imagePath' - 'token' - 'bookingStatus';
  return res(true, 'SUCCESS', '', d);
end $$;

-- 공개: 성명+휴대폰으로 본인의 확정 결과서 목록
create or replace function consult_report_mine(p_name text, p_phone text) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare r registrations;
begin
  if btrim(coalesce(p_name, '')) = '' or norm_phone(p_phone) !~ '^010\d{8}$' then
    return res(false, 'INVALID_INPUT', '성명과 휴대폰번호를 확인해 주세요.'); end if;
  r := consult_who(p_name, p_phone);
  if r.id is null then return res(true, 'SUCCESS', '', '[]'); end if;
  return res(true, 'SUCCESS', '', coalesce((select jsonb_agg(jsonb_build_object('token', c.token, 'startAt', sl.start_at, 'location', sl.location,
      'finalizedAt', c.finalized_at) order by sl.start_at desc)
    from consult_reports c join consult_bookings b on b.id = c.booking_id join consult_slots sl on sl.id = b.slot_id
    where b.registration_id = r.id and c.status = 'FINAL'), '[]'));
end $$;

revoke all on function report_payload(bigint), consult_report_get(bigint), consult_report_save(bigint, text, date, text, jsonb, boolean),
  consult_report_list(), consult_report_public(uuid), consult_report_mine(text, text) from public, anon, authenticated;
grant execute on function consult_report_get(bigint), consult_report_save(bigint, text, date, text, jsonb, boolean), consult_report_list() to authenticated;
grant execute on function consult_report_public(uuid), consult_report_mine(text, text) to anon, authenticated;
notify pgrst, 'reload schema';

select proname as 함수, has_function_privilege('anon', oid, 'execute') as anon_실행, has_function_privilege('authenticated', oid, 'execute') as 로그인_실행
from pg_proc where pronamespace = 'public'::regnamespace and proname like 'consult_report%' order by 1;
