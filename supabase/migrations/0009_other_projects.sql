-- 우리 법인에 배정되지 않은 과제('타 법인 과제')도 신청·접수할 수 있게 합니다. 여러 번 실행해도 안전합니다.
--  · 배정 과제(과제 목록에 있는 것): 지금처럼 과제번호 조회 → 연구개발기관 선택 → 전문기관 자동
--  · 그 밖의 과제: 연구개발기관명을 직접 입력, 전문기관은 선택(모르면 '기타(모름)') → 신청자 표에 '타 법인 과제' 로 표시
--  · 끄는 법: update settings set value = 'off' where key = 'allow_other_projects';   (다시 켜려면 'on')

insert into agencies(name) values ('기타(모름)') on conflict do nothing;
insert into settings(key, value) values ('allow_other_projects', 'on') on conflict (key) do nothing;

alter table registrations add column if not exists other_project boolean not null default false;
alter table waitlist      add column if not exists other_project boolean not null default false;
alter table walkins       add column if not exists other_project boolean not null default false;

create or replace function allow_other() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select value from settings where key = 'allow_other_projects'), 'off') = 'on'
$$;

-- 우리 과제 목록에 있고(사용 중) 연구개발기관 목록도 있는 과제인가
create or replace function is_listed_project(p_project text) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from projects p where upper(btrim(p.project_no)) = upper(btrim(coalesce(p_project, ''))) and p.enabled)
     and exists (select 1 from project_orgs o where upper(btrim(o.project_no)) = upper(btrim(coalesce(p_project, ''))))
$$;

-- 저장될 때 '타 법인 과제' 여부를 자동으로 표시 (일반 신청·대기·승인·현장접수 모두)
create or replace function mark_other_project() returns trigger
language plpgsql set search_path = public as $$
begin
  new.other_project := btrim(coalesce(new.project_no, '')) <> '' and not is_listed_project(new.project_no);
  return new;
end $$;
drop trigger if exists trg_other_reg on registrations;  create trigger trg_other_reg  before insert on registrations for each row execute function mark_other_project();
drop trigger if exists trg_other_wait on waitlist;      create trigger trg_other_wait before insert on waitlist      for each row execute function mark_other_project();
drop trigger if exists trg_other_walk on walkins;       create trigger trg_other_walk before insert on walkins       for each row execute function mark_other_project();
update registrations set other_project = btrim(project_no) <> '' and not is_listed_project(project_no);
update waitlist      set other_project = btrim(project_no) <> '' and not is_listed_project(project_no);
update walkins       set other_project = btrim(project_no) <> '' and not is_listed_project(project_no);

create or replace function check_project(p_project text) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare k text := upper(btrim(coalesce(p_project, ''))); orgs jsonb; ags text[];
begin
  if k = '' or length(k) > 100 or k like '=%' then return res(false, 'INVALID_INPUT', '과제번호를 확인해 주세요.'); end if;
  if not is_listed_project(k) then
    if allow_other() then
      return res(true, 'OTHER_PROJECT', '우리 법인 배정 과제가 아니어서 「타 법인 과제」로 접수됩니다. 연구개발기관명을 직접 입력하고 전문기관을 선택해 주세요.',
        jsonb_build_object('projectId', p_project, 'eligible', true, 'other', true, 'organizations', '[]'::jsonb, 'agencyName', ''));
    end if;
    return res(true, 'SUCCESS', '신청 가능한 과제번호가 아닙니다.', jsonb_build_object('projectId', p_project, 'eligible', false));
  end if;
  select coalesce(jsonb_agg(org_name order by org_name), '[]'), array_agg(distinct agency)
    into orgs, ags from project_orgs where upper(btrim(project_no)) = k;
  if array_length(ags, 1) <> 1 then
    return res(false, 'PROJECT_ORGANIZATION_ERROR', '기관 정보를 확인할 수 없습니다. 관리자에게 문의해 주세요.');
  end if;
  return res(true, 'SUCCESS', '조회 완료 · 전문기관을 자동 선택했습니다. 연구개발기관을 선택해 주세요.',
    jsonb_build_object('projectId', p_project, 'eligible', true, 'other', false, 'organizations', orgs, 'agencyName', ags[1]));
end $$;

create or replace function validate_applicant(p jsonb, out msg text, out code text)
language plpgsql stable security definer set search_path = public as $$
declare ph text := norm_phone(p->>'phone'); em text := btrim(coalesce(p->>'email', ''));
        nm text := btrim(coalesce(p->>'name', '')); org text := btrim(coalesce(p->>'organizationName', ''));
        pj text := btrim(coalesce(p->>'projectId', '')); ag text := btrim(coalesce(p->>'agencyName', ''));
        k text := upper(btrim(coalesce(p->>'projectId', '')));
begin
  if coalesce((p->>'privacyConsent')::boolean, false) is not true then
    msg := '개인정보 수집·이용 동의가 필요합니다.'; code := 'CONSENT_REQUIRED'; return; end if;
  if coalesce(p->>'sessionId', '') = '' or pj = '' or nm = '' or org = '' or ph = '' or em = '' then
    msg := '필수 항목을 모두 입력해 주세요.'; code := 'INVALID_INPUT'; return; end if;
  if not exists (select 1 from agencies where name = ag) then
    msg := '전문기관을 목록에서 선택해 주세요.'; code := 'INVALID_AGENCY'; return; end if;
  if ph !~ '^010\d{8}$' then msg := '휴대폰번호를 010-1234-5678 형식으로 입력해 주세요.'; code := 'INVALID_PHONE'; return; end if;
  if length(em) > 254 or em !~ '^[^\s@]+@[^\s@]+\.[^\s@]+$' then
    msg := '올바른 이메일 주소를 입력해 주세요.'; code := 'INVALID_EMAIL'; return; end if;
  if length(nm) > 50 or length(org) > 100 or length(pj) > 100 then
    msg := '입력값의 길이를 확인해 주세요.'; code := 'INVALID_INPUT'; return; end if;
  if nm like '=%' or org like '=%' or pj like '=%' or em like '=%' then
    msg := '입력값에 허용되지 않는 문자가 있습니다.'; code := 'INVALID_INPUT'; return; end if;
  if is_listed_project(k) then
    if not exists (select 1 from project_orgs where upper(btrim(project_no)) = k and org_name = org and agency = ag) then
      msg := '선택한 연구개발기관·전문기관이 과제번호와 일치하지 않습니다.'; code := 'INVALID_ORGANIZATION'; return; end if;
  elsif not allow_other() then
    msg := '신청 가능한 과제번호가 아닙니다.'; code := 'INVALID_PROJECT'; return;
  end if;
end $$;

revoke all on function allow_other(), is_listed_project(text), mark_other_project() from public, anon, authenticated;
revoke all on function check_project(text) from public;
grant execute on function check_project(text) to anon, authenticated;
notify pgrst, 'reload schema';

select (select value from settings where key = 'allow_other_projects') as 타법인과제_허용,
       (select count(*) from registrations where other_project) as 타법인_신청수;
