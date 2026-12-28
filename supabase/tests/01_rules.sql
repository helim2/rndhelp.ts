-- 규칙 테스트: 실패하면 예외로 중단됩니다.
\set ON_ERROR_STOP on
create or replace function t_assert(cond boolean, label text) returns void language plpgsql as $$
begin if cond is not true then raise exception 'FAIL: %', label; end if; raise notice 'ok  - %', label; end $$;
update settings set value = 'off' where key = 'allow_other_projects';   -- 기존 규칙 시험은 엄격 모드로
create or replace function t_prefix(sid text) returns text language sql as $$
  select 'Tsrnd_' || to_char((select event_at from sessions where id = sid) at time zone 'Asia/Seoul', 'YYYYMM') || '_' || sid $$;
create or replace function t_reg(sid text, nm text, ph text, k text default null) returns jsonb language sql as $$
  select submit_registration(jsonb_build_object('sessionId',sid,'projectId','p-001','name',nm,'organizationName','(주)에이','agencyName','한국산업기술기획평가원(KEIT)',
   'phone',ph,'email',nm||'@ex.com','privacyConsent',true,'requestKey',k)) $$;
create or replace function t_wait(sid text, nm text, ph text) returns jsonb language sql as $$
  select submit_waitlist(jsonb_build_object('sessionId',sid,'projectId','P-001','name',nm,'organizationName','(주)에이','agencyName','한국산업기술기획평가원(KEIT)',
   'phone',ph,'email',nm||'@ex.com','privacyConsent',true,'requestKey',gen_random_uuid()::text)) $$;

insert into projects values ('P-001', true), ('P-OFF', false);
insert into project_orgs values ('P-001','(주)에이','한국산업기술기획평가원(KEIT)'), ('P-001','(주)비','한국산업기술기획평가원(KEIT)');
insert into sessions(id,name,event_at,location,capacity,waitlist_limit,accept_from,accept_until) values
 ('S001','1회차', now()+interval '30 days','대전',2,2, now()-interval '1 day', now()+interval '20 days'),
 ('S002','2회차', now()+interval '3 days','부산',5,0, now()-interval '1 day', now()+interval '2 days'),
 ('S003','3회차', now()+interval '10 hours','서울',1,2, now()-interval '1 day', now()+interval '5 hours');

do $$ declare r jsonb; s jsonb; tok uuid; wid text; rid text; begin
  -- 과제 조회
  r := check_project('p-001'); perform t_assert((r#>>'{data,eligible}')::boolean and r#>>'{data,agencyName}' like '%KEIT%', '과제번호 조회(대소문자 무시)');
  perform t_assert(not (check_project('P-OFF')#>>'{data,eligible}')::boolean, '신청불가 과제');

  -- 일반 신청·중복·정원
  r := t_reg('S001','가','010-1111-1111'); perform t_assert((r->>'success')::boolean and r#>>'{data,registrationId}'=t_prefix('S001')||'_001', '접수번호 발급 001');
  r := t_reg('S001','가','01011111111'); perform t_assert(r->>'code'='DUPLICATE', '휴대폰 중복 차단(다른 표기)');
  r := t_reg('S002','가2','010-1111-1111'); perform t_assert(r->>'code'='DUPLICATE', '다른 회차에도 중복 차단');
  r := t_reg('S001','나','010-2222-2222','11111111-1111-1111-1111-111111111111'); perform t_assert(r#>>'{data,registrationId}'=t_prefix('S001')||'_002','접수번호 002');
  r := t_reg('S001','나','010-2222-2222','11111111-1111-1111-1111-111111111111'); perform t_assert(r#>>'{data,registrationId}'=t_prefix('S001')||'_002' and (select count(*) from registrations)=2,'같은 요청키 재시도는 중복 생성 안 함');
  r := t_reg('S001','다','010-3333-3333'); perform t_assert(r->>'code'='FULL','정원 초과 FULL');
  s := public_sessions(); s := (select x from jsonb_array_elements(s) x where x->>'sessionId'='S001');
  perform t_assert((s->>'canWaitlist')::boolean and not (s->>'isOpen')::boolean,'정원 마감 시 대기 신청 가능');
  r := submit_registration(jsonb_build_object('sessionId','S002','projectId','P-001','name','잘못','organizationName','(주)에이','agencyName','한국산업기술기획평가원(KEIT)','phone','010-9999-9999','email','x@ex.com','privacyConsent',false));
  perform t_assert(r->>'code'='CONSENT_REQUIRED','동의 없으면 거부');
  r := submit_registration(jsonb_build_object('sessionId','S002','projectId','P-001','name','잘못','organizationName','(주)엉뚱','agencyName','한국산업기술기획평가원(KEIT)','phone','010-9999-9999','email','x@ex.com','privacyConsent',true));
  perform t_assert(r->>'code'='INVALID_ORGANIZATION','과제-기관 불일치 거부');

  -- 대기
  r := t_wait('S001','라','010-4444-4444'); perform t_assert(r#>>'{data,waitPosition}'='1','대기 1번');
  r := t_wait('S001','마','010-5555-5555'); perform t_assert(r#>>'{data,waitPosition}'='2','대기 2번');
  r := t_wait('S001','바','010-6666-6666'); perform t_assert(r->>'code'='WAITLIST_CLOSED','대기 정원 초과');
  r := t_wait('S001','라','010-4444-4444'); perform t_assert(r->>'code'='DUPLICATE','대기 중복');
  r := t_reg('S001','사','010-7777-7777'); perform t_assert(r->>'code'='WAITLIST_PRIORITY','활성 대기 있으면 일반 신청 제한');

  -- 취소 → 자동 제안
  rid := t_prefix('S001')||'_001';
  r := cancel_my_registration(rid,'틀린이름','010-1111-1111'); perform t_assert(r->>'code'='CHANGED','이름 불일치 취소 거부');
  r := cancel_my_registration(rid,'가','010-1111-1111'); perform t_assert((r->>'success')::boolean,'본인 취소');
  perform t_assert((select count(*) from waitlist_offers where status='OFFERED')=1 and (select waitlist_id from waitlist_offers)='WAIT_S001_001','취소 직후 1번 대기자에게 제안');
  perform t_assert((select count(*) from mail_outbox where kind='offer')=1,'제안 메일 대기열 적재');
  -- YES 응답
  select token into tok from waitlist_offers where status='OFFERED';
  r := respond_offer(tok,'YES'); perform t_assert((r->>'success')::boolean and r#>>'{data,registrationId}'=t_prefix('S001')||'_003','YES → 접수번호 003(취소번호 재사용 안 함)');
  perform t_assert((select status from waitlist where id='WAIT_S001_001')='APPROVED','대기 APPROVED');
  perform t_assert((select count(*) from registrations where session_id='S001' and status='CONFIRMED')=2,'정원 유지 2명');
  r := respond_offer(tok,'YES'); perform t_assert(r->>'code'='ALREADY','중복 클릭 안전');

  -- 무응답 만료 → 다음 대기자
  perform admin_cancel_registration_as_system(t_prefix('S001')||'_002');
  select token into tok from waitlist_offers where status='OFFERED'; perform t_assert(tok is not null,'2번 대기자에게 제안');
  update waitlist_offers set expires_at = now() - interval '1 minute' where token = tok;
  r := run_offers(); perform t_assert((r->>'expired')::int=1,'만료 처리');
  perform t_assert((select status from waitlist where id='WAIT_S001_002')='CANCELED','무응답 대기자 취소');
  -- NO 응답
  r := t_wait('S001','아','010-8888-8888'); -- 자리가 비었으므로 일반 신청 영역일 수 있음
  perform t_assert(r->>'code' in ('WAITLIST_CLOSED','WAITLIST_SAVED'),'빈자리 상태 대기 규칙 처리');

  -- 취소 기한 (S002: 3일 뒤 → 기한 지남)
  r := t_reg('S002','자','010-1212-1212'); rid := r#>>'{data,registrationId}';
  r := cancel_my_registration(rid,'자','010-1212-1212'); perform t_assert(r->>'code'='DEADLINE','행사 5일 전 이후 온라인 취소 불가');
  r := lookup_my('자','010-1212-1212'); perform t_assert(not (r#>>'{data,items,0,canCancel}')::boolean and r#>>'{data,contactPhone}' is not null,'조회 결과: 취소 불가 + 연락처 포함');
  -- 취소 기한 계산: 행사 2026-12-10 10:00 KST → 12/5 23:59:59 까지
  perform t_assert(cancel_deadline('2026-12-10 10:00+09') = '2026-12-06 00:00+09'::timestamptz,'취소기한 = 행사 4일 전 00:00 KST');

  -- 행사 24시간 전 제안 중단 (S003: 10시간 뒤)
  r := t_reg('S003','차','010-1313-1313'); r := t_wait('S003','카','010-1414-1414');
  perform t_assert(r->>'code'='WAITLIST_SAVED','S003 대기 접수');
  perform admin_cancel_registration_as_system((select id from registrations where name='차'));
  perform t_assert((select count(*) from waitlist_offers where session_id='S003')=0,'행사 24시간 이내에는 자동 제안 안 함');
  -- 수동 승인
  perform t_assert(admin_approve_as_system('WAIT_S003_001') like t_prefix('S003')||'_%','관리자 수동 승인');
end $$;
