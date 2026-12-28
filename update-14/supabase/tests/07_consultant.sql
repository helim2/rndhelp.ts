\set ON_ERROR_STOP on
-- 컨설턴트 화면(내 상담) 테스트
insert into staff(user_id, email, role, consultant_name) values
  ('00000000-0000-0000-0000-0000000000c1','park@test','staff','가컨'),
  ('00000000-0000-0000-0000-0000000000c2','choi@test','staff','나컨'),
  ('00000000-0000-0000-0000-0000000000c3','none@test','staff',null);
select set_config('request.jwt.claims','{"sub":"00000000-0000-0000-0000-0000000000aa","email":"admin@test"}',false);
insert into sessions(id,name,event_at,location,capacity,waitlist_limit,accept_from,accept_until) values
 ('K100','컨설턴트회차', now()+interval '30 days','컨설턴트시',20,0, now()-interval '1 day', now()+interval '20 days');
do $$ declare r jsonb; d date; slot bigint; b1 bigint; b2 bigint; rid1 text; rid2 text; begin
  d := ((select event_at from sessions where id='K100') at time zone 'Asia/Seoul')::date;
  perform admin_consult_generate('컨설턴트시', d, '10:00', '10:30', 30, null, null, array['가컨','나컨']);
  select min(id) into slot from consult_slots where location='컨설턴트시';
  rid1 := t_reg('K100','컨가','010-8000-0001')#>>'{data,registrationId}'; rid2 := t_reg('K100','컨나','010-8000-0002')#>>'{data,registrationId}';
  perform consult_book('컨가','010-8000-0001', slot, 1); perform consult_book('컨나','010-8000-0002', slot, 0);
  select id into b1 from consult_bookings where registration_id = rid1; select id into b2 from consult_bookings where registration_id = rid2;
  -- 가컨 로그인
  perform set_config('request.jwt.claims','{"sub":"00000000-0000-0000-0000-0000000000c1","email":"park@test"}',false);
  r := consult_my_list(); perform t_assert((r->>'success')::boolean and r#>>'{data,consultant}'='가컨' and jsonb_array_length(r#>'{data,bookings}')=1 and not (r#>>'{data,isAdmin}')::boolean and not (r#>>'{data,canPick}')::boolean,'컨설턴트는 자기 상담만 보임');
  r := consult_set_result(b2, 'DONE'); perform t_assert(r->>'code'='FORBIDDEN','남의 상담은 처리 불가');
  r := consult_set_result(b1, 'DONE'); perform t_assert((r->>'success')::boolean and (select result from consult_bookings where id=b1)='DONE','상담 완료 처리');
  r := consult_set_result(b1, 'NOSHOW'); perform t_assert((select result from consult_bookings where id=b1)='NOSHOW','불참으로 변경');
  r := consult_set_result(b1, 'XX'); perform t_assert(r->>'code'='INVALID_INPUT','잘못된 구분은 거절');
  r := consult_set_result(b1, ''); perform t_assert((select result from consult_bookings where id=b1) is null,'비우면 예정으로 되돌림');
  -- 공용 계정(컨설턴트 이름 미연결): 컨설턴트를 골라서 보고 처리
  perform set_config('request.jwt.claims','{"sub":"00000000-0000-0000-0000-0000000000c3","email":"none@test"}',false);
  r := consult_my_list(); perform t_assert((r->>'success')::boolean and (r#>>'{data,canPick}')::boolean and jsonb_array_length(r#>'{data,bookings}')>=2 and jsonb_array_length(r#>'{data,consultants}')>=2,'공용 계정은 컨설턴트 목록과 전체 상담을 봄');
  r := consult_my_list('나컨'); perform t_assert(jsonb_array_length(r#>'{data,bookings}')=1 and r#>>'{data,bookings,0,consultant}'='나컨','공용 계정이 컨설턴트를 골라 볼 수 있음');
  r := consult_set_result(b2, 'NOSHOW'); perform t_assert((r->>'success')::boolean,'공용 계정은 선택한 컨설턴트 상담을 처리 가능');
  r := consult_set_result(b2, ''); perform t_assert((r->>'success')::boolean,'되돌리기');
  -- 결과서 확정 → 자동 상담 완료
  perform set_config('request.jwt.claims','{"sub":"00000000-0000-0000-0000-0000000000c2","email":"choi@test"}',false);
  r := consult_report_save(b2, '시험과제', d, '나컨', '[{"q":"질문","a":"답변"}]', true);
  perform t_assert((r->>'success')::boolean and (select result from consult_bookings where id=b2)='DONE','결과서 확정 시 상담 완료로 자동 표시');
  -- 관리자
  perform set_config('request.jwt.claims','{"sub":"00000000-0000-0000-0000-0000000000aa","email":"admin@test"}',false);
  r := consult_my_list(); perform t_assert((r#>>'{data,isAdmin}')::boolean and (r#>>'{data,canPick}')::boolean and jsonb_array_length(r#>'{data,bookings}')>=2 and jsonb_array_length(r#>'{data,consultants}')>=2,'관리자는 전체와 컨설턴트 목록을 봄');
  r := consult_my_list('나컨'); perform t_assert(jsonb_array_length(r#>'{data,bookings}')=1,'관리자가 컨설턴트를 골라 볼 수 있음');
  r := consult_set_result(b1, 'DONE'); perform t_assert((r->>'success')::boolean,'관리자는 누구 상담이든 처리 가능');
end $$;
set role anon;
do $$ begin
  begin perform consult_my_list(); perform t_assert(false,'x'); exception when insufficient_privilege then perform t_assert(true,'anon 은 내 상담 조회 불가'); end;
  begin perform consult_set_result(1,'DONE'); perform t_assert(false,'x'); exception when insufficient_privilege then perform t_assert(true,'anon 은 처리 불가'); end;
end $$;
reset role;
