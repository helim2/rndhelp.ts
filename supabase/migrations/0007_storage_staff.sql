-- 관리자 화면에서 상담 이미지를 열 수 있게 합니다. 여러 번 실행해도 안전합니다.
-- (이미지 읽기 규칙이 is_staff() 를 호출하는데, 로그인 사용자에게 실행 권한이 없어 막혀 있었습니다.)
grant execute on function public.is_staff() to authenticated;
notify pgrst, 'reload schema';

select has_function_privilege('authenticated', 'public.is_staff()', 'execute') as 로그인_실행,
       has_function_privilege('anon', 'public.is_staff()', 'execute') as anon_실행,
       (select count(*) from pg_policies where schemaname = 'storage' and policyname = 'consult_images_staff_read') as 읽기규칙;
