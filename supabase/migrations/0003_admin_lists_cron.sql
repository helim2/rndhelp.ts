-- 관리자 화면용 목록 조회 + 자동 제안 예약

create or replace function admin_list(p_session text default null) returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform require_admin();
  return jsonb_build_object(
    'registrations', coalesce((select jsonb_agg(to_jsonb(r) - 'request_key' order by r.session_id, r.id)
                               from registrations r where p_session is null or r.session_id = p_session), '[]'),
    'waitlist', coalesce((select jsonb_agg(to_jsonb(w) - 'request_key' order by w.session_id, w.seq)
                          from waitlist w where p_session is null or w.session_id = p_session), '[]'),
    'offers', coalesce((select jsonb_agg(to_jsonb(o) - 'token' order by o.offered_at)
                        from waitlist_offers o where p_session is null or o.session_id = p_session), '[]'),
    'sessions', coalesce((select jsonb_agg(to_jsonb(v) order by v.event_at) from v_session_state v), '[]'));
end $$;

create or replace function admin_audit(p_limit int default 200) returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform require_admin();
  return coalesce((select jsonb_agg(to_jsonb(a) order by a.id desc) from (select * from audit_log order by id desc limit least(p_limit, 1000)) a), '[]');
end $$;

create or replace function admin_update_session(p_id text, p_patch jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare k text; allowed text[] := array['name','event_at','location','capacity','waitlist_limit','accept_from','accept_until','waitlist_close_at','status'];
begin
  perform require_admin(); perform lock_all();
  if not exists (select 1 from sessions where id = p_id) then return res(false, 'NOT_FOUND', '회차를 찾을 수 없습니다.'); end if;
  for k in select jsonb_object_keys(p_patch) loop
    if not k = any(allowed) then return res(false, 'INVALID_INPUT', '수정할 수 없는 항목: ' || k); end if;
  end loop;
  if p_patch ? 'capacity' and (p_patch->>'capacity')::int < (select count(*) from registrations where session_id = p_id and status = 'CONFIRMED') then
    return res(false, 'INVALID_INPUT', '정원을 현재 신청 인원보다 작게 줄일 수 없습니다.');
  end if;
  update sessions set
    name = coalesce(p_patch->>'name', name), event_at = coalesce((p_patch->>'event_at')::timestamptz, event_at),
    location = coalesce(p_patch->>'location', location), capacity = coalesce((p_patch->>'capacity')::int, capacity),
    waitlist_limit = coalesce((p_patch->>'waitlist_limit')::int, waitlist_limit),
    accept_from = coalesce((p_patch->>'accept_from')::timestamptz, accept_from),
    accept_until = coalesce((p_patch->>'accept_until')::timestamptz, accept_until),
    waitlist_close_at = case when p_patch ? 'waitlist_close_at' then (p_patch->>'waitlist_close_at')::timestamptz else waitlist_close_at end,
    status = coalesce(p_patch->>'status', status)
  where id = p_id;
  perform log_audit(p_id, 'SESSION_UPDATE', '', p_patch::text);
  perform run_offers();
  return res(true, 'SUCCESS', '회차 설정을 저장했습니다.');
end $$;

grant execute on function admin_list(text), admin_audit(int), admin_update_session(text, jsonb) to authenticated;

-- 대기자 자동 제안: 10분마다. Supabase 에서는 Database > Extensions 에서 pg_cron 을 켠 뒤 실행됩니다.
do $$ begin
  if exists (select 1 from pg_available_extensions where name = 'pg_cron') then
    create extension if not exists pg_cron;
    perform cron.unschedule(jobid) from cron.job where jobname = 'seol-run-offers';
    perform cron.schedule('seol-run-offers', '*/10 * * * *', 'select public.run_offers()');
  else
    raise notice 'pg_cron 이 없어 예약을 건너뜁니다. Supabase 대시보드에서 pg_cron 을 켠 뒤 이 파일을 다시 실행하세요.';
  end if;
end $$;
