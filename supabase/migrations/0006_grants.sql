-- 함수 실행 권한을 한 번에 다시 맞춥니다. 여러 번 실행해도 안전합니다.
-- (화면이 호출하는 함수만 열고, 내부 도우미 함수는 계속 닫아 둡니다.)
do $$
declare r record;
  pub  text[] := array['public_sessions','check_project','submit_registration','submit_waitlist','lookup_my','cancel_my_registration',
                       'cancel_my_waitlist','respond_offer','consult_status','consult_book','consult_change','consult_cancel','consult_set_question'];
  auth text[] := array['register_walkin','set_attendance','staff_roster','staff_find','admin_summary','admin_cancel_registration',
                       'admin_change_session','admin_update_registration','admin_approve_waitlist','admin_cancel_waitlist','admin_run_offers',
                       'admin_list','admin_audit','admin_update_session','admin_consult_generate','admin_consult_slot_update',
                       'admin_consult_cancel','admin_consult_list','admin_offer_link'];
begin
  for r in select p.oid::regprocedure as f, p.proname from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and p.proname = any(pub || auth) loop
    execute format('revoke all on function %s from public, anon, authenticated', r.f);
    if r.proname = any(pub) then execute format('grant execute on function %s to anon, authenticated', r.f);
    else execute format('grant execute on function %s to authenticated', r.f); end if;
  end loop;
end $$;
notify pgrst, 'reload schema';

-- 확인: 모두 true 여야 정상입니다.
select proname as 함수,
       has_function_privilege('anon', oid, 'execute') as anon_실행,
       has_function_privilege('authenticated', oid, 'execute') as 로그인_실행
from pg_proc where pronamespace = 'public'::regnamespace
  and proname in ('public_sessions','submit_registration','consult_status','consult_book','admin_list','admin_consult_list','staff_find','admin_offer_link')
order by proname;
