-- 로컬 테스트용: Supabase 가 기본 제공하는 역할만 흉내 냅니다 (Supabase 에서는 실행하지 않음)
do $$ begin
  if not exists (select 1 from pg_roles where rolname='anon') then create role anon nologin; end if;
  if not exists (select 1 from pg_roles where rolname='authenticated') then create role authenticated nologin; end if;
end $$;
grant usage on schema public to anon, authenticated;
