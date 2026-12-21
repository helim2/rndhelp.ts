-- 컨설턴트마다 계정을 만들지 않아도 되게 합니다. 여러 번 실행해도 안전합니다.
--  · 컨설턴트 이름이 연결된 계정(staff.consultant_name 있음) : 지금처럼 자기 상담만 보고 처리
--  · 컨설턴트 이름이 연결되지 않은 직원 계정(공용 계정)  : 화면에서 '컨설턴트 1, 컨설턴트 2 …' 를 골라 그 상담을 보고 처리
--  · 관리자 : 전체/선택 모두 가능
create or replace function consult_my_list(p_consultant text default null) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare eff text; adm boolean := is_admin(); pick boolean;
begin
  perform require_staff();
  pick := adm or my_consultant() is null;
  if pick then eff := nullif(btrim(coalesce(p_consultant, '')), ''); else eff := my_consultant(); end if;
  return res(true, 'SUCCESS', '', jsonb_build_object(
    'consultant', eff, 'isAdmin', adm, 'canPick', pick,
    'consultants', case when pick then coalesce((select jsonb_agg(distinct c order by c) from consult_slots s, unnest(s.consultants) c), '[]') else '[]'::jsonb end,
    'bookings', coalesce((select jsonb_agg(jsonb_build_object('id', b.id, 'startAt', sl.start_at, 'endAt', sl.end_at, 'location', sl.location,
        'consultant', b.consultant, 'companions', b.companions, 'question', b.question, 'imagePath', b.image_path, 'status', b.status,
        'result', b.result, 'name', r.name, 'phone', r.phone, 'org', r.org_name, 'project', r.project_no, 'otherProject', r.other_project,
        'registrationId', r.id, 'reportStatus', coalesce(c.status, 'NONE'), 'canceledAt', b.canceled_at)
        order by sl.start_at, b.consultant)
      from consult_bookings b join consult_slots sl on sl.id = b.slot_id join registrations r on r.id = b.registration_id
      left join consult_reports c on c.booking_id = b.id
      where eff is null or b.consultant = eff), '[]')));
end $$;

create or replace function consult_set_result(p_booking bigint, p_result text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare b consult_bookings; v text := nullif(btrim(coalesce(p_result, '')), '');
begin
  perform require_staff(); perform lock_all();
  if v is not null and v not in ('DONE', 'NOSHOW') then return res(false, 'INVALID_INPUT', '처리 구분이 올바르지 않습니다.'); end if;
  select * into b from consult_bookings where id = p_booking;
  if not found or b.status <> 'BOOKED' then return res(false, 'NOT_FOUND', '진행 중인 상담 신청을 찾을 수 없습니다.'); end if;
  if not is_admin() and my_consultant() is not null and b.consultant is distinct from my_consultant() then
    return res(false, 'FORBIDDEN', '본인에게 배정된 상담만 처리할 수 있습니다.'); end if;
  update consult_bookings set result = v, result_at = case when v is null then null else now() end,
         result_by = case when v is null then null else actor() end where id = p_booking;
  perform log_audit(b.registration_id, 'CONSULT_RESULT', coalesce(b.result, ''), coalesce(v, ''), p_booking::text || ' / ' || b.consultant);
  return res(true, 'SUCCESS', case v when 'DONE' then '상담 완료로 처리했습니다.' when 'NOSHOW' then '불참으로 처리했습니다.' else '예정 상태로 되돌렸습니다.' end);
end $$;

revoke all on function consult_my_list(text), consult_set_result(bigint, text) from public, anon, authenticated;
grant execute on function consult_my_list(text), consult_set_result(bigint, text) to authenticated;
notify pgrst, 'reload schema';
select '적용 완료' as 결과;
