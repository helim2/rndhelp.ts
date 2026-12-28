\set ON_ERROR_STOP on
-- 타 법인 과제 허용 테스트
select set_config('request.jwt.claims','{"sub":"00000000-0000-0000-0000-0000000000aa","email":"admin@test"}',false);
insert into sessions(id,name,event_at,location,capacity,waitlist_limit,accept_from,accept_until) values
 ('O100','타법인회차', now()+interval '30 days','타법인시',20,0, now()-interval '1 day', now()+interval '20 days');
do $$ declare r jsonb; s jsonb; begin
  update settings set value = 'on' where key = 'allow_other_projects';
  r := check_project('p-001'); perform t_assert((r#>>'{data,eligible}')::boolean and not (r#>>'{data,other}')::boolean and jsonb_array_length(r#>'{data,organizations}')>0,'배정 과제는 기존처럼 기관 목록과 전문기관이 나옴');
  r := check_project('ZZ-타법인-1'); perform t_assert((r#>>'{data,eligible}')::boolean and (r#>>'{data,other}')::boolean and r->>'code'='OTHER_PROJECT','목록에 없는 과제는 타 법인 과제로 조회됨');
  s := submit_registration(jsonb_build_object('sessionId','O100','projectId','ZZ-타법인-1','name','타법인','organizationName','외부기관(주)','agencyName','기타(모름)','phone','010-7000-0001','email','o@t.kr','privacyConsent',true));
  perform t_assert((s->>'success')::boolean,'타 법인 과제 신청 성공');
  perform t_assert((select other_project from registrations where phone='01070000001'),'신청자에 타 법인 표시가 저장됨');
  perform t_assert(not (select other_project from registrations r where r.project_no='p-001' limit 1),'배정 과제 신청자는 표시 없음');
  s := submit_registration(jsonb_build_object('sessionId','O100','projectId','p-001','name','틀림','organizationName','엉뚱한기관','agencyName','기타(모름)','phone','010-7000-0002','email','o@t.kr','privacyConsent',true));
  perform t_assert(s->>'code'='INVALID_ORGANIZATION','배정 과제는 목록과 다른 기관이면 여전히 거절');
  s := submit_registration(jsonb_build_object('sessionId','O100','projectId','ZZ-2','name','무기관','organizationName','외부','agencyName','없는기관','phone','010-7000-0003','email','o@t.kr','privacyConsent',true));
  perform t_assert(s->>'code'='INVALID_AGENCY','전문기관은 목록에서만 선택 가능');
  s := submit_registration(jsonb_build_object('sessionId','O100','projectId','=cmd','name','위험','organizationName','외부','agencyName','기타(모름)','phone','010-7000-0004','email','o@t.kr','privacyConsent',true));
  perform t_assert(not (s->>'success')::boolean,'= 로 시작하는 위험한 입력은 거절');
  update settings set value = 'off' where key = 'allow_other_projects';
  r := check_project('ZZ-타법인-9'); perform t_assert(not (r#>>'{data,eligible}')::boolean,'설정을 끄면 목록에 없는 과제는 신청 불가');
  s := submit_registration(jsonb_build_object('sessionId','O100','projectId','ZZ-타법인-9','name','꺼짐','organizationName','외부','agencyName','기타(모름)','phone','010-7000-0005','email','o@t.kr','privacyConsent',true));
  perform t_assert(s->>'code'='INVALID_PROJECT','설정을 끄면 신청 거절');
  update settings set value = 'on' where key = 'allow_other_projects';
end $$;
set role anon;
do $$ begin
  begin perform allow_other(); perform t_assert(false,'x'); exception when insufficient_privilege then perform t_assert(true,'내부 함수는 anon 이 직접 호출 불가'); end;
  perform t_assert((check_project('p-001')->>'success')::boolean,'anon 도 과제 조회 가능');
end $$;
reset role;
-- 접수번호의 연월은 행사 월을 따름
do $$ declare r jsonb; begin
  insert into sessions(id,name,event_at,location,capacity,waitlist_limit,accept_from,accept_until) values
   ('M100','월시험', '2027-03-20 01:00+00',  '월시',5,0, now()-interval '1 day', now()+interval '20 days');
  r := submit_registration(jsonb_build_object('sessionId','M100','projectId','p-001','name','월','organizationName','(주)에이','agencyName','한국산업기술기획평가원(KEIT)','phone','010-7100-0001','email','m@t.kr','privacyConsent',true));
  perform t_assert(r#>>'{data,registrationId}' = 'Tsrnd_202703_M100_001','접수번호 연월 = 행사 월(2027-03)');
end $$;
