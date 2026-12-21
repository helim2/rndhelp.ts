-- 관리자가 '안내 중'인 대기자의 응답 링크를 직접 확인·전달할 수 있게 함 (메일 발송 연결 전 운영/리허설용)
create or replace function admin_offer_link(p_wait text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare t uuid; exp timestamptz;
begin
  perform require_admin();
  select token, expires_at into t, exp from waitlist_offers where waitlist_id = p_wait and status = 'OFFERED' and expires_at > now();
  if t is null then return res(false, 'NOT_FOUND', '진행 중인 안내가 없습니다.'); end if;
  perform log_audit(p_wait, 'OFFER_LINK_VIEWED', '', '');
  return res(true, 'SUCCESS', '', jsonb_build_object('token', t, 'expiresAt', exp));
end $$;
revoke all on function admin_offer_link(text) from public, anon, authenticated;
grant execute on function admin_offer_link(text) to authenticated;

-- 새 함수가 API 에 바로 보이도록 스키마 캐시를 다시 읽게 함
notify pgrst, 'reload schema';
