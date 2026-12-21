\set ON_ERROR_STOP on
-- 직원 계정 준비
insert into staff values ('00000000-0000-0000-0000-0000000000bb','staff@test','staff') on conflict do nothing;
grant select on all tables in schema public to anon;   -- 일부러 열어도 RLS 가 막는지 확인하기 위한 테스트 전용 부여

-- 1) anon: 테이블 직접 조회는 RLS 로 0행, 관리자·직원 함수는 거부
set role anon;
do $$ declare n int; r jsonb; begin
  select count(*) into n from registrations;  perform t_assert(n = 0, 'anon 은 신청자 테이블을 읽을 수 없음(RLS)');
  select count(*) into n from mail_outbox;    perform t_assert(n = 0, 'anon 은 메일 대기열을 읽을 수 없음');
  begin perform admin_cancel_registration('x'); perform t_assert(false, 'anon 관리자 함수 차단');
  exception when insufficient_privilege then perform t_assert(true, 'anon 은 관리자 함수 실행 불가'); end;
  begin perform run_offers(); perform t_assert(false, 'run_offers 차단');
  exception when insufficient_privilege then perform t_assert(true, 'anon 은 run_offers 실행 불가'); end;
  r := public_sessions(); perform t_assert(jsonb_array_length(r) = 3, 'anon 은 공개 회차 목록 조회 가능');
  begin insert into registrations(id,session_id,project_no,name,org_name,agency,phone,email) values ('hack','S001','p','a','b','한국산업기술기획평가원(KEIT)','01000000000','a@b.c');
        perform t_assert(false, 'anon 직접 insert 차단');
  exception when insufficient_privilege then perform t_assert(true, 'anon 직접 insert 불가'); end;
end $$;
reset role;

-- 2) 일반 직원(staff): 현장 기능만, 관리자 기능은 불가
select id as pre_id from registrations where session_id='S002' and status='CONFIRMED' limit 1 \gset
select set_config('t.rid', :'pre_id', false);
set role authenticated;
select set_config('request.jwt.claims','{"sub":"00000000-0000-0000-0000-0000000000bb","email":"staff@test"}',false);
do $$ declare r jsonb; rid text; begin
  begin perform admin_cancel_registration('x'); perform t_assert(false, 'staff 관리자 함수 차단');
  exception when insufficient_privilege then perform t_assert(true, 'staff 는 관리자 함수 실행 불가'); end;
  rid := current_setting('t.rid');
  r := set_attendance(rid, '참석'); perform t_assert((r->>'success')::boolean, 'staff 출석 체크');
  r := set_attendance(rid, '참석', '김대리', '010-5000-5000'); perform t_assert((r->>'success')::boolean, '대리참석 기록');
  r := set_attendance(rid, '불참', '김대리'); perform t_assert(r->>'code'='INVALID_INPUT', '대리참석은 불참으로 기록 불가');
  r := register_walkin(jsonb_build_object('sessionId','S002','organizationName','(주)현장','agencyName','우주항공청(KASA)','name','현장인','phone','010-9090-9090','privacyConsent',true,'requestKey',gen_random_uuid()::text));
  perform t_assert(r#>>'{data,walkinId}'='WALKIN_S002_001', '현장접수 번호 발급 + 자동 참석');
  r := register_walkin(jsonb_build_object('sessionId','S002','organizationName','(주)현장','agencyName','우주항공청(KASA)','name','현장인','phone','010-9090-9090','privacyConsent',true));
  perform t_assert(r->>'code'='DUPLICATE', '현장접수 중복 차단');
  r := register_walkin(jsonb_build_object('sessionId','S002','organizationName','x','agencyName','우주항공청(KASA)','name','가','phone','010-1212-1212','privacyConsent',true));
  perform t_assert(r->>'code'='DUPLICATE', '사전신청 번호로 현장접수 차단');
  r := staff_roster('S002'); perform t_assert(jsonb_array_length(r) = 2, '명단 = 사전 1 + 현장 1');
  perform t_assert((select count(*) from jsonb_array_elements(r) x where x->>'proxyName' = '김대리') = 1, '명단에 대리참석 표시');
  r := admin_summary(); perform t_assert((select (x->>'proxyAttended')::int from jsonb_array_elements(r) x where x->>'sessionId'='S002') = 1, '집계: 대리참석 1');
end $$;
reset role;

-- 3) 로그인 안 한 authenticated(직원 아님): 직원 함수 거부
set role authenticated;
select set_config('request.jwt.claims','{"sub":"00000000-0000-0000-0000-0000000000cc","email":"stranger@test"}',false);
do $$ begin
  begin perform staff_roster('S002'); perform t_assert(false, '비직원 명단 차단');
  exception when insufficient_privilege then perform t_assert(true, '직원이 아닌 로그인 사용자는 명단 조회 불가'); end;
end $$;
reset role;

-- 4) 관리자: 회차 변경(강제), 수정
select set_config('request.jwt.claims','{"sub":"00000000-0000-0000-0000-0000000000aa","email":"admin@test"}',false);
do $$ declare r jsonb; rid text; begin
  rid := current_setting('t.rid');
  update sessions set capacity = 1 where id = 'S001';
  r := admin_change_session(rid,'S001','정원'); perform t_assert(r->>'code'='FULL', '정원이 찬 회차로 변경 불가');
  update sessions set capacity = 10 where id = 'S001';
  update waitlist set status='CANCELED' where session_id='S001' and status='WAITING';
  update sessions set accept_until = now() - interval '1 hour' where id = 'S001';
  r := admin_change_session(rid,'S001','마감'); perform t_assert(r->>'code'='CLOSED', '접수 마감 회차로는 일반 변경 불가 (주우성 사례)');
  r := admin_change_session(rid,'S001','마감 후 이동', true); perform t_assert((r->>'success')::boolean, '강제 변경은 마감 후에도 가능');
  perform t_assert((select session_id from registrations where id = rid) = 'S001' and rid like '%_S002_%', '접수번호는 유지, 회차만 변경');
  perform t_assert((select session_id from attendance where person_id = rid) = 'S001', '출석 기록의 회차도 함께 이동');
  r := admin_update_registration(rid, '{"memo":"대리: 홍길동"}'); perform t_assert((r->>'success')::boolean, '비고 수정');
  r := admin_update_registration(rid, '{"phone":"01000000000"}'); perform t_assert(r->>'code'='INVALID_INPUT', '휴대폰은 이 경로로 수정 불가');
  perform t_assert((select count(*) from audit_log) > 5, '관리 이력 기록됨');
end $$;

do $$ declare r jsonb; begin
  r := admin_list('S001'); perform t_assert(jsonb_array_length(r->'registrations') >= 1 and not (r->'offers'->0 ? 'token'), '관리자 목록 조회 (제안 토큰은 숨김)');
  r := admin_update_session('S001', '{"waitlist_close_at":"2020-01-01T00:00:00Z"}'); perform t_assert((r->>'success')::boolean, '대기 마감 시각 설정');
  perform t_assert(not (select (x->>'canWaitlist')::boolean from jsonb_array_elements(public_sessions()) x where x->>'sessionId'='S001'), '대기 마감 시각이 지나면 대기 신청 불가');
end $$;
