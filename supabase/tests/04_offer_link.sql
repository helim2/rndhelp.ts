\set ON_ERROR_STOP on
select set_config('request.jwt.claims','{"sub":"00000000-0000-0000-0000-0000000000aa","email":"admin@test"}',false);
insert into sessions(id,name,event_at,location,capacity,waitlist_limit,accept_from,accept_until) values
 ('L100','링크회차', now()+interval '30 days','링크시',1,2, now()-interval '1 day', now()+interval '20 days');
do $$ declare r jsonb; rid text; begin
  rid := t_reg('L100','링크가','010-5000-0001')#>>'{data,registrationId}';
  perform t_wait('L100','링크나','010-5000-0002');
  perform cancel_my_registration(rid,'링크가','010-5000-0001');
  r := admin_offer_link('WAIT_L100_001'); perform t_assert((r->>'success')::boolean and (r#>>'{data,token}') ~ '^[0-9a-f-]{36}$','관리자가 안내 링크 토큰 확인');
  r := respond_offer((r#>>'{data,token}')::uuid, 'YES'); perform t_assert((r->>'success')::boolean,'링크로 응답하면 확정');
  r := admin_offer_link('WAIT_L100_001'); perform t_assert(r->>'code'='NOT_FOUND','응답 후에는 링크 없음');
end $$;
set role anon;
do $$ begin begin perform admin_offer_link('x'); perform t_assert(false,'x'); exception when insufficient_privilege then perform t_assert(true,'anon 은 안내 링크 조회 불가'); end; end $$;
reset role;
