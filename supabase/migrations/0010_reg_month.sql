-- 접수번호의 연월(예: 202612)을 '그 회차의 행사 월'로 자동 정합니다.  예) Tsrnd_202701_S005_012
--  · settings.reg_prefix 는 'Tsrnd' 만 있어도 되고, 기존 값 'Tsrnd_202612' 처럼 연월이 붙어 있어도 됩니다(연월 부분은 무시).
--  · 이미 발급된 접수번호는 바뀌지 않습니다. 행사일을 다른 달로 옮겨도 이미 받은 번호는 유지되고, 이후 신청부터 새 달이 붙습니다.
create or replace function next_reg_id(sid text) returns text
language plpgsql as $$
declare n int; ym text; base text;
begin
  select to_char(event_at at time zone 'Asia/Seoul', 'YYYYMM') into ym from sessions where id = sid;
  base := regexp_replace(setting('reg_prefix'), '_\d{6}$', '');
  insert into reg_counters(session_id, last_seq) values (sid, 1)
  on conflict (session_id) do update set last_seq = reg_counters.last_seq + 1
  returning last_seq into n;
  return base || '_' || coalesce(ym, '000000') || '_' || sid || '_' || lpad(n::text, 3, '0');
end $$;
select '적용 완료 · 앞으로 발급되는 접수번호의 연월은 회차 행사 월을 따릅니다.' as 결과;
