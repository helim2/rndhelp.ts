-- 컨설턴트 전용 화면('내 상담')용: 로그인 계정을 컨설턴트 이름에 연결하고, 상담 완료/불참을 기록합니다. 여러 번 실행해도 안전합니다.
alter table staff add column if not exists consultant_name text;                    -- 이 계정이 담당하는 컨설턴트 이름(상담 시간대에 쓴 이름과 같아야 함)
alter table consult_bookings add column if not exists result    text check (result in ('DONE','NOSHOW'));
alter table consult_bookings add column if not exists result_at timestamptz;
alter table consult_bookings add column if not exists result_by text;

create or replace function my_consultant() returns text
language sql stable security definer set search_path = public as $$
  select nullif(btrim(consultant_name), '') from staff where user_id = nullif(jwt_claim('sub'), '')::uuid
$$;

-- 내 상담 목록. 컨설턴트 계정은 자기 상담만, 관리자는 전체(또는 이름으로 골라서) 봅니다.
create or replace function consult_my_list(p_consultant text default null) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare eff text; adm boolean := is_admin();
begin
  perform require_staff();
  if adm then eff := nullif(btrim(coalesce(p_consultant, '')), '');
  else eff := my_consultant();
    if eff is null then return res(false, 'NO_CONSULTANT', '이 계정에 컨설턴트 이름이 연결되어 있지 않습니다. 관리자에게 문의해 주세요.'); end if;
  end if;
  return res(true, 'SUCCESS', '', jsonb_build_object(
    'consultant', eff, 'isAdmin', adm,
    'consultants', case when adm then coalesce((select jsonb_agg(distinct c order by c) from consult_slots s, unnest(s.consultants) c), '[]') else '[]'::jsonb end,
    'bookings', coalesce((select jsonb_agg(jsonb_build_object('id', b.id, 'startAt', sl.start_at, 'endAt', sl.end_at, 'location', sl.location,
        'consultant', b.consultant, 'companions', b.companions, 'question', b.question, 'imagePath', b.image_path, 'status', b.status,
        'result', b.result, 'name', r.name, 'phone', r.phone, 'org', r.org_name, 'project', r.project_no, 'otherProject', r.other_project,
        'registrationId', r.id, 'reportStatus', coalesce(c.status, 'NONE'), 'canceledAt', b.canceled_at)
        order by sl.start_at, b.consultant)
      from consult_bookings b join consult_slots sl on sl.id = b.slot_id join registrations r on r.id = b.registration_id
      left join consult_reports c on c.booking_id = b.id
      where eff is null or b.consultant = eff), '[]')));
end $$;

-- 상담 완료 / 불참 기록 (p_result 를 비우면 '예정'으로 되돌림)
create or replace function consult_set_result(p_booking bigint, p_result text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare b consult_bookings; v text := nullif(btrim(coalesce(p_result, '')), '');
begin
  perform require_staff(); perform lock_all();
  if v is not null and v not in ('DONE', 'NOSHOW') then return res(false, 'INVALID_INPUT', '처리 구분이 올바르지 않습니다.'); end if;
  select * into b from consult_bookings where id = p_booking;
  if not found or b.status <> 'BOOKED' then return res(false, 'NOT_FOUND', '진행 중인 상담 신청을 찾을 수 없습니다.'); end if;
  if not is_admin() and b.consultant is distinct from my_consultant() then
    return res(false, 'FORBIDDEN', '본인에게 배정된 상담만 처리할 수 있습니다.'); end if;
  update consult_bookings set result = v, result_at = case when v is null then null else now() end,
         result_by = case when v is null then null else actor() end where id = p_booking;
  perform log_audit(b.registration_id, 'CONSULT_RESULT', coalesce(b.result, ''), coalesce(v, ''), p_booking::text);
  return res(true, 'SUCCESS', case v when 'DONE' then '상담 완료로 처리했습니다.' when 'NOSHOW' then '불참으로 처리했습니다.' else '예정 상태로 되돌렸습니다.' end);
end $$;

-- 결과서를 확정하면 상담 완료로 자동 표시(이미 불참 등으로 처리했다면 그대로 둠)
create or replace function trg_report_done() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.status = 'FINAL' then update consult_bookings set result = 'DONE', result_at = now(), result_by = new.updated_by where id = new.booking_id and result is null; end if;
  return new;
end $$;
drop trigger if exists trg_report_done on consult_reports;
create trigger trg_report_done after insert or update of status on consult_reports for each row execute function trg_report_done();

revoke all on function my_consultant(), trg_report_done(), consult_my_list(text), consult_set_result(bigint, text) from public, anon, authenticated;
grant execute on function consult_my_list(text), consult_set_result(bigint, text) to authenticated;
notify pgrst, 'reload schema';

select '적용 완료' as 결과, (select count(*) from staff where consultant_name is not null) as 컨설턴트_연결_계정수;
