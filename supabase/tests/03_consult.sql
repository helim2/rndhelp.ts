\set ON_ERROR_STOP on
-- 상담 + 끝 4자리 검색 테스트 (독립 데이터)
select set_config('request.jwt.claims','{"sub":"00000000-0000-0000-0000-0000000000aa","email":"admin@test"}',false);
insert into staff values ('00000000-0000-0000-0000-0000000000aa','admin@test','admin') on conflict do nothing;
insert into staff values ('00000000-0000-0000-0000-0000000000bb','staff@test','staff') on conflict do nothing;
insert into sessions(id,name,event_at,location,capacity,waitlist_limit,accept_from,accept_until) values
 ('C100','상담회차',now() + interval '30 days', '테스트시', 50, 0, now()-interval '1 day', now()+interval '400 days'),
 ('C101','임박회차', now() + interval '3 days', '임박시', 50, 0, now()-interval '1 day', now()+interval '2 days');
update sessions set event_at = (date_trunc('day', now() at time zone 'Asia/Seoul') + interval '30 days 10 hours') at time zone 'Asia/Seoul' where id = 'C100';

do $$ declare r jsonb; d date; a text; b text; c text; slot1 bigint; slot2 bigint; n int; tel text; begin
  d := ((select event_at from sessions where id='C100') at time zone 'Asia/Seoul')::date;
  r := admin_consult_generate('테스트시', d, '10:00', '13:00', 30, '12:00', '13:00', array['김컨','이컨']);
  perform t_assert((r->>'success')::boolean and (r#>>'{data,count}')::int = 4, '상담 시간대 생성(점심 12~13시 제외 → 4칸)');
  r := admin_consult_generate('테스트시', d, '10:00', '13:00', 30, '12:00', '13:00', array['김컨','이컨']);
  perform t_assert((r#>>'{data,count}')::int = 0, '같은 시간대 중복 생성 안 함');
  select min(id), max(id) into slot1, slot2 from consult_slots where location='테스트시';

  a := t_reg('C100','상담가','010-1000-0001')#>>'{data,registrationId}';
  b := t_reg('C100','상담나','010-1000-0002')#>>'{data,registrationId}';
  c := t_reg('C100','상담다','010-1000-0003')#>>'{data,registrationId}';
  r := consult_status('상담가','010-1000-0001');
  perform t_assert((r->>'success')::boolean and jsonb_array_length(r#>'{data,slots}') = 4 and (r#>>'{data,open}')::boolean, '확정자는 상담 시간대 4칸 조회');
  r := consult_status('없는사람','010-1999-9999'); perform t_assert(r->>'code'='NOT_ELIGIBLE','신청 내역 없으면 상담 불가');
  r := consult_book('상담가','010-1000-0001', slot1, 1); perform t_assert((r->>'success')::boolean and r#>>'{data,consultant}'='김컨','신청 → 1번 컨설턴트 자동 배정');
  r := consult_book('상담나','010-1000-0002', slot1, 0); perform t_assert(r#>>'{data,consultant}'='이컨','같은 시간 두 번째 → 2번 컨설턴트');
  r := consult_book('상담다','010-1000-0003', slot1, 0); perform t_assert(r->>'code'='FULL','컨설턴트 수만큼 차면 마감');
  r := consult_book('상담가','010-1000-0001', slot2, 0); perform t_assert(r->>'code'='ALREADY','1인 1건');
  r := consult_book('상담다','010-1000-0003', slot2, 9); perform t_assert(r->>'code'='INVALID_INPUT','동행 인원 한도');
  -- 변경
  r := consult_change('상담다','010-1000-0003', slot2, 0); perform t_assert(r->>'code'='NOT_FOUND','신청 없이 변경 불가');
  r := consult_change('상담가','010-1000-0001', slot2, 2); perform t_assert((r->>'success')::boolean,'시간 변경');
  r := consult_book('상담다','010-1000-0003', slot1, 0); perform t_assert(r#>>'{data,consultant}'='김컨','변경 후 비워진 자리에 신청 가능');
  r := consult_change('상담다','010-1000-0003', slot1 + 0, 0);
  r := consult_change('상담다','010-1000-0003', slot2, null); r := consult_change('상담다','010-1000-0003', slot2, null);
  -- 질문·이미지
  r := consult_set_question('상담가','010-1000-0001','세액공제 질문','11111111-2222-3333-4444-555555555555.png'); perform t_assert((r->>'success')::boolean,'질문·이미지 경로 저장');
  r := consult_set_question('상담가','010-1000-0001','x','../../etc/passwd'); perform t_assert(r->>'code'='INVALID_INPUT','이미지 경로 검증');
  perform t_assert((select question from consult_bookings where registration_id = a and status='BOOKED') = '세액공제 질문','질문 저장됨');
  -- 설명회 취소 → 상담 자동 취소
  r := cancel_my_registration(b,'상담나','010-1000-0002');
  perform t_assert((select status from consult_bookings where registration_id = b) = 'CANCELED','설명회 취소 시 상담도 함께 취소');
  -- 마감 (임박 회차는 행사 5일 전 0시가 이미 지남)
  perform admin_consult_generate('임박시', ((now() + interval '3 days') at time zone 'Asia/Seoul')::date, '09:00','10:00',30,null,null,array['가']);
  c := t_reg('C101','임박','010-1000-0004')#>>'{data,registrationId}';
  r := consult_book('임박','010-1000-0004', (select id from consult_slots where location='임박시' limit 1), 0); perform t_assert(r->>'code'='CLOSED','행사 5일 전 0시 이후 상담 신청 마감');
  -- 다른 장소 시간대는 선택 불가
  r := consult_book('상담다','010-1000-0003', (select id from consult_slots where location='임박시' limit 1), 0); perform t_assert(r->>'code' in ('NOT_FOUND','ALREADY'),'다른 장소 시간대 선택 불가');
  -- 관리자 목록
  r := admin_consult_list(); perform t_assert(jsonb_array_length(r->'slots') >= 5 and jsonb_array_length(r->'bookings') >= 3,'관리자 상담 목록');
  r := admin_consult_slot_update(slot2, array['김컨'], null); perform t_assert(not (r->>'success')::boolean,'배정된 컨설턴트 목록 축소 불가');

  -- 끝 4자리 검색 (직원)
  perform set_config('request.jwt.claims','{"sub":"00000000-0000-0000-0000-0000000000bb","email":"staff@test"}',true);
  perform t_reg('C100','동명이','010-2222-7777'); perform t_reg('C100','동끝삼','010-3333-7777'); perform t_reg('C101','타회차','010-4444-7777');
  r := staff_find('7777','C100'); perform t_assert(jsonb_array_length(r) = 2, '끝 4자리 같은 2명 → 목록 2건(드롭다운)');
  r := staff_find('0003','C100'); perform t_assert(jsonb_array_length(r) = 1 and r->0->>'name'='상담다' and r->0->>'consultAt' is not null,'끝 4자리 1건 + 상담 시각 표시');
  r := staff_find('7777','C100', true); perform t_assert(jsonb_array_length(r) = 3 and (select count(*) from jsonb_array_elements(r) x where (x->>'otherSession')::boolean) = 1,'다른 회차 포함 검색');
  r := staff_find('12','C100'); perform t_assert(jsonb_array_length(r) = 0,'4자리가 아니면 빈 결과');
  r := staff_find('9998','C100'); perform t_assert(jsonb_array_length(r) = 0,'일치 없음 → 현장접수 안내');
end $$;

-- 권한: anon 은 관리자·직원 상담 함수 불가, 테이블 직접 조회 불가
set role anon;
do $$ declare n int; begin
  begin perform admin_consult_list(); perform t_assert(false,'x'); exception when insufficient_privilege then perform t_assert(true,'anon 은 상담 관리자 함수 불가'); end;
  begin perform staff_find('1234','C100'); perform t_assert(false,'x'); exception when insufficient_privilege then perform t_assert(true,'anon 은 끝4자리 검색 불가'); end;
  begin perform admin_list(); perform t_assert(false,'x'); exception when insufficient_privilege then perform t_assert(true,'anon 은 admin_list 불가(0003 보강)'); end;
  select count(*) into n from consult_bookings; perform t_assert(n = 0,'anon 은 상담 신청 테이블 직접 조회 불가');
  perform t_assert((consult_status('상담가','010-1000-0001')->>'success')::boolean,'anon 은 본인 확인 후 상담 조회 가능');
end $$;
reset role;
