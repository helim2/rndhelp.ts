\set ON_ERROR_STOP on
-- 상담 결과서 테스트
select set_config('request.jwt.claims','{"sub":"00000000-0000-0000-0000-0000000000aa","email":"admin@test"}',false);
insert into sessions(id,name,event_at,location,capacity,waitlist_limit,accept_from,accept_until) values
 ('R100','결과서회차', now()+interval '30 days','결과시',20,0, now()-interval '1 day', now()+interval '20 days');
do $$ declare r jsonb; rid text; slot bigint; bid bigint; tok uuid; d date; begin
  d := ((select event_at from sessions where id='R100') at time zone 'Asia/Seoul')::date;
  perform admin_consult_generate('결과시', d, '10:00', '11:00', 30, null, null, array['박컨']);
  select min(id) into slot from consult_slots where location='결과시';
  rid := t_reg('R100','결과가','010-6000-0001')#>>'{data,registrationId}';
  perform consult_book('결과가','010-6000-0001', slot, 0);
  perform consult_set_question('결과가','010-6000-0001','회의비 증빙이 궁금합니다.');
  select id into bid from consult_bookings where registration_id = rid;
  r := consult_report_get(bid);
  perform t_assert((r->>'success')::boolean and r#>>'{data,status}'='NONE' and r#>>'{data,items,0,q}'='회의비 증빙이 궁금합니다.' and r#>>'{data,consultantName}'='박컨'
     and r#>>'{data,agency}' is not null and r#>>'{data,email}' is not null,'처음 열면 신청자 질문과 담당 컨설턴트가 미리 채워짐');
  r := consult_report_save(bid,'', d, '박컨', '[{"q":"질문1","a":""}]', true); perform t_assert(r->>'code'='INVALID_INPUT','답변 없이는 확정 불가');
  r := consult_report_save(bid,'', d, '박컨', '[{"q":"질문1","a":"답변1"}]', true); perform t_assert(r->>'code'='INVALID_INPUT','과제명 없이는 확정 불가');
  r := consult_report_save(bid,'시험과제', d, '박컨', '[{"q":"질문1","a":"답변1"},{"q":"","a":""},{"q":"질문2","a":"답변2"}]', false);
  perform t_assert((r->>'success')::boolean and jsonb_array_length(r#>'{data,items}')=2 and r#>>'{data,status}'='DRAFT','임시저장(빈 행은 제외, 질문·답변 2쌍)');
  tok := (r#>>'{data,token}')::uuid;
  r := consult_report_public(tok); perform t_assert(r->>'code'='NOT_FOUND','임시저장 상태는 링크로 받을 수 없음');
  r := consult_report_mine('결과가','010-6000-0001'); perform t_assert(jsonb_array_length(r->'data')=0,'임시저장은 본인 목록에도 안 보임');
  r := consult_report_save(bid,'시험과제', d, '박컨', '[{"q":"질문1","a":"답변1"},{"q":"질문2","a":"답변2"}]', true);
  perform t_assert((r->>'success')::boolean and r#>>'{data,status}'='FINAL' and (r#>>'{data,token}')::uuid = tok,'확정(링크 토큰 유지)');
  r := consult_report_public(tok);
  perform t_assert((r->>'success')::boolean and r#>>'{data,items,1,a}'='답변2' and r#>>'{data,projectName}'='시험과제' and not (r->'data' ? 'imagePath') and not (r->'data' ? 'phone'),'확정되면 링크로 조회(휴대폰·이미지 경로 제외)');
  r := consult_report_mine('결과가','010-6000-0001'); perform t_assert(jsonb_array_length(r->'data')=1,'본인 확인으로 결과서 목록 조회');
  r := consult_report_mine('다른사람','010-6000-0001'); perform t_assert(jsonb_array_length(r->'data')=0,'다른 이름은 조회 불가');
  r := consult_report_save(bid,'시험과제', d, '박컨', '[{"q":"질문1","a":"답변1"}]', false);
  r := consult_report_public(tok); perform t_assert(r->>'code'='NOT_FOUND','확정 취소하면 다시 비공개');
  r := consult_report_list(); perform t_assert(jsonb_array_length(r)>=1,'작성 현황 목록');
end $$;
set role anon;
do $$ begin
  begin perform consult_report_get(1); perform t_assert(false,'x'); exception when insufficient_privilege then perform t_assert(true,'anon 은 결과서 편집 불가'); end;
  begin perform consult_report_list(); perform t_assert(false,'x'); exception when insufficient_privilege then perform t_assert(true,'anon 은 목록 조회 불가'); end;
  perform t_assert((consult_report_public(gen_random_uuid())->>'code')='NOT_FOUND','anon 도 토큰 조회 함수는 호출 가능');
end $$;
reset role;
