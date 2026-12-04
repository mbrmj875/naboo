/* اختبار 20261209_wa_messages_hub_stats.sql — قراءة فقط. */
do $test$
declare
  v_a uuid := 'a66b5bad-953e-48d7-9aef-6bbe1f7f172d';
  v jsonb;
begin
  if has_function_privilege('anon', 'public.wa_messages_hub_stats(integer)', 'execute') then
    raise exception 'TEST_FAIL anon can call hub stats';
  end if;
  begin
    perform public.wa_messages_hub_stats(30);
    raise exception 'TEST_FAIL no auth allowed';
  exception when raise_exception then
    if sqlerrm <> 'not_authenticated' then raise; end if;
  end;
  perform set_config('request.jwt.claims', json_build_object('sub', v_a, 'role', 'authenticated')::text, true);
  v := public.wa_messages_hub_stats(30);
  if (v -> 'logs' -> 'oil_change_card' ->> 'total')::int
     <> (select count(*) from public.whatsapp_message_logs where tenant_user_id = v_a
         and template_key = 'oil_change_card' and created_at >= now() - interval '30 days') then
    raise exception 'TEST_FAIL card total %', v;
  end if;
  if (v -> 'followup' ->> 'queued')::int
     <> (select count(*) from public.wa_oil_followup_jobs where tenant_user_id = v_a and status = 'queued') then
    raise exception 'TEST_FAIL queued %', v;
  end if;
  raise notice 'hub stats ok: %', v;
end;
$test$;
