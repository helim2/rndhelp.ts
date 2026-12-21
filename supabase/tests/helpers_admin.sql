-- 테스트 전용: JWT 없이 관리자 함수 본문을 호출하기 위한 래퍼 (staff 테이블에 임시 관리자 등록 후 호출)
create or replace function admin_cancel_registration_as_system(p text) returns jsonb language plpgsql as $$
begin perform set_config('request.jwt.claims','{"sub":"00000000-0000-0000-0000-0000000000aa","email":"admin@test"}',true);
  insert into staff values ('00000000-0000-0000-0000-0000000000aa','admin@test','admin') on conflict do nothing;
  return admin_cancel_registration(p,'test'); end $$;
create or replace function admin_approve_as_system(p text) returns text language plpgsql as $$
declare r jsonb; begin perform set_config('request.jwt.claims','{"sub":"00000000-0000-0000-0000-0000000000aa","email":"admin@test"}',true);
  insert into staff values ('00000000-0000-0000-0000-0000000000aa','admin@test','admin') on conflict do nothing;
  r := admin_approve_waitlist(p); return coalesce(r#>>'{data,registrationId}', r->>'message'); end $$;
