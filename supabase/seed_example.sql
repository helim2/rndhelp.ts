-- 예시 데이터. 실제 값으로 고쳐서 Supabase SQL Editor 에서 실행하세요. (시각은 +09 = 한국 시간)
-- 접수번호 접두사는 settings.reg_prefix 에서 바꿉니다. 예) update settings set value='Tsrnd_202706' where key='reg_prefix';

insert into sessions(id, name, event_at, location, capacity, waitlist_limit, accept_from, accept_until, waitlist_close_at) values
  ('S001', '대전 1회차', '2027-06-01 10:00+09', '대전 ○○○', 100, 20, '2027-05-10 09:00+09', '2027-05-31 18:00+09', null),
  ('S002', '대전 2회차', '2027-06-01 14:00+09', '대전 ○○○', 100, 20, '2027-05-10 09:00+09', '2027-05-31 18:00+09', null),
  ('S003', '부산 1회차', '2027-06-03 10:00+09', '부산 ○○○',  74, 10, '2027-05-10 09:00+09', '2027-06-01 18:00+09', '2027-06-01 18:00+09'),
  ('S004', '부산 2회차', '2027-06-03 14:00+09', '부산 ○○○',  74, 10, '2027-05-10 09:00+09', '2027-06-01 18:00+09', '2027-06-01 18:00+09');

-- 과제·기관 목록은 기존 시트(과제목록 / 과제기관목록)를 CSV 로 내려받아
-- Table Editor > projects / project_orgs > Import data from CSV 로 올리는 것이 편합니다.
--   projects(project_no, enabled)           ← 과제번호, 신청가능(Y→true)
--   project_orgs(project_no, org_name, agency) ← 과제번호, 연구개발기관명, 전문기관
-- 과제번호 앞자리 0 이 지워지지 않도록 CSV 를 엑셀로 다시 저장하지 마세요.

-- 직원 등록: Authentication > Users 에서 이메일로 초대(Invite)한 뒤, 그 사용자의 UUID 를 아래에 넣습니다.
-- insert into staff(user_id, email, role) values ('<UUID>', 'admin@example.com', 'admin');
-- insert into staff(user_id, email, role) values ('<UUID>', 'desk@example.com',  'staff');
