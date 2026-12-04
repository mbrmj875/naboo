/*
  اختبار 20261210_wa_campaigns.sql — لا يترك أثراً: يُشغَّل مع الهجرة داخل معاملة تنتهي بخطأ مقصود
  (TEST_OK في رسالة الخطأ = نجاح كل الفحوص). يعمل باسم محل رقمه خاص وله أكبر عدد زبائن،
  وباسم محل على رقم نابو المشترك. لا يُرسل شيء لأحد: البوابة لا تُستدعى هنا.
*/
do $test$
declare
  v_own uuid;
  v_shared uuid;
  v_p jsonb;
  v_n integer;
  v_all integer;
  v_tpl uuid;
  v_tpl2 uuid;
  v_res jsonb;
  v_camp uuid;
  v_phones jsonb;
  v_bal0 integer;
  v_bal integer;
  v_log uuid;
  v_ids uuid[];
  v_car text;
  v_first text;
  procedure_as text;
begin
  -- ── الصلاحيات ──
  if has_table_privilege('anon', 'public.wa_campaigns', 'select') then
    raise exception 'TEST_FAIL anon reads campaigns'; end if;
  if has_table_privilege('authenticated', 'public.wa_campaign_recipients', 'insert')
     or has_table_privilege('authenticated', 'public.wa_campaign_templates', 'update') then
    raise exception 'TEST_FAIL clients write campaign tables directly'; end if;
  if has_function_privilege('authenticated', 'public.wa_campaign_claim_batch(integer, timestamptz)', 'execute')
     or has_function_privilege('authenticated', 'public.wa_campaign_charge_extra(uuid)', 'execute')
     or has_function_privilege('authenticated', 'public.wa_campaign_audience_rows(uuid, jsonb)', 'execute') then
    raise exception 'TEST_FAIL internal functions callable by clients'; end if;

  -- ── التطبيع ──
  if public.wa_campaign_car_key('  كورولا  ') <> public.wa_campaign_car_key('كورولا')
     or public.wa_campaign_car_key('سيّارة إلنترا') is null
     or public.wa_campaign_car_key('أكسنت') <> public.wa_campaign_car_key('اكسنت') then
    raise exception 'TEST_FAIL car key normalize'; end if;

  select g.user_id into v_shared from public.tenant_whatsapp_gateways g
  where g.whatsapp_provider = 'dualhook' limit 1;
  select g.user_id into v_own from public.tenant_whatsapp_gateways g
  where g.whatsapp_provider = 'cloud_api' and coalesce(g.cloud_waba_id, '') <> ''
  order by (select count(*) from public.whatsapp_message_logs l
            where l.tenant_user_id = g.user_id and l.template_key = 'oil_change_card') desc
  limit 1;

  -- ── الرقم المشترك ممنوع ──
  perform set_config('request.jwt.claims', json_build_object('sub', v_shared, 'role', 'authenticated')::text, true);
  v_p := public.wa_campaign_audience_preview('{}'::jsonb);
  if (v_p ->> 'allowed')::boolean or v_p ->> 'reason' <> 'shared_number' then
    raise exception 'TEST_FAIL shared number allowed: %', v_p; end if;
  begin
    perform public.wa_campaign_template_save(null, null, null, 'offer');
    raise exception 'TEST_FAIL shared saved template';
  exception when others then
    if sqlerrm <> 'shared_number' then raise; end if;
  end;

  -- ── الزبائن ──
  perform set_config('request.jwt.claims', json_build_object('sub', v_own, 'role', 'authenticated')::text, true);
  v_p := public.wa_campaign_audience_preview('{}'::jsonb, 5);
  v_all := (v_p ->> 'count')::int;
  if not (v_p ->> 'allowed')::boolean or v_all < 3 or jsonb_array_length(v_p -> 'rows') <> 5
     or (v_p ->> 'units_needed')::int <> v_all * 2 then
    raise exception 'TEST_FAIL preview all: %', v_p - 'rows'; end if;
  select count(distinct public.wa_phone_key(to_phone)) into v_n from public.whatsapp_message_logs
  where tenant_user_id = v_own and template_key = 'oil_change_card'
    and status in ('sent', 'delivered', 'read') and created_at > now() - interval '365 days';
  if v_n <> v_all then raise exception 'TEST_FAIL audience % vs distinct phones %', v_all, v_n; end if;

  v_n := (public.wa_campaign_audience_preview('{"absent_days": 60}'::jsonb) ->> 'count')::int;
  if v_n > v_all then raise exception 'TEST_FAIL absent filter grew'; end if;
  if exists (select 1 from public.wa_campaign_audience_rows(v_own, '{"absent_days": 60}'::jsonb)
             where last_visit >= now() - interval '60 days') then
    raise exception 'TEST_FAIL absent filter let recent visitors in'; end if;

  v_car := public.wa_campaign_car_list() -> 0 ->> 'car';
  v_n := (public.wa_campaign_audience_preview(jsonb_build_object('cars', jsonb_build_array(v_car))) ->> 'count')::int;
  if v_car is null or v_n < 1 or v_n > v_all
     or v_n <> ((public.wa_campaign_car_list() -> 0 ->> 'count')::int) then
    raise exception 'TEST_FAIL car filter % → %', v_car, v_n; end if;

  select jsonb_agg(phone) into v_phones from (
    select phone from public.wa_campaign_audience_rows(v_own, '{}'::jsonb) order by phone_key limit 3) x;
  v_first := v_phones ->> 0;
  if (public.wa_campaign_audience_preview(jsonb_build_object('phones', v_phones)) ->> 'count')::int <> 3 then
    raise exception 'TEST_FAIL manual phones'; end if;

  -- من أوقف لا يظهر
  insert into public.wa_recipient_consent (tenant_user_id, phone_key, status, source)
  values (v_own, public.wa_phone_key(v_first), 'opted_out', 'customer_reply')
  on conflict (tenant_user_id, phone_key) do update set status = 'opted_out', source = 'customer_reply';
  if (public.wa_campaign_audience_preview('{}'::jsonb) ->> 'count')::int <> v_all - 1
     or (public.wa_campaign_audience_preview(jsonb_build_object('phones', v_phones)) ->> 'count')::int <> 2 then
    raise exception 'TEST_FAIL opted-out customer still in audience'; end if;
  delete from public.wa_recipient_consent where tenant_user_id = v_own and phone_key = public.wa_phone_key(v_first);

  -- ── القوالب ──
  v_tpl := public.wa_campaign_template_save(null, null, null, 'offer');
  if public.wa_campaign_template_save(null, null, null, 'offer') <> v_tpl then
    raise exception 'TEST_FAIL ready template copied twice'; end if;
  begin
    perform public.wa_campaign_template_save(null, 'x', 'نص فيه {{1}} متغير', null);
    raise exception 'TEST_FAIL raw braces accepted';
  exception when others then if sqlerrm <> 'use_token_buttons' then raise; end if; end;
  v_tpl2 := public.wa_campaign_template_save(null, 'عرضي', 'مرحباً {الاسم}، عندنا خصم اليوم في {المحل}.', null);

  v_res := public.wa_campaign_create(v_tpl, jsonb_build_object('phones', v_phones), '{"offer":"خصم 10%"}');
  if v_res ->> 'error' <> 'template_not_approved' then raise exception 'TEST_FAIL draft template used: %', v_res; end if;

  update public.wa_campaign_templates set status = 'approved', meta_name = 'mk_test_offer' where id = v_tpl;
  update public.wa_campaign_templates set status = 'approved', meta_name = 'mk_test_mine' where id = v_tpl2;

  -- تعديل نص قالب معتمد يعيده مسودة
  perform public.wa_campaign_template_save(v_tpl2, 'عرضي', 'مرحباً {الاسم}، خصم جديد في {المحل}.', null);
  if (select status from public.wa_campaign_templates where id = v_tpl2) <> 'draft' then
    raise exception 'TEST_FAIL edited template kept approval'; end if;

  v_res := public.wa_campaign_create(v_tpl, jsonb_build_object('phones', v_phones), '{}');
  if v_res ->> 'error' <> 'offer_required' then raise exception 'TEST_FAIL offer required: %', v_res; end if;
  v_res := public.wa_campaign_create(v_tpl, jsonb_build_object('phones', v_phones), jsonb_build_object('offer', E'سطر\nثان'));
  if v_res ->> 'error' <> 'offer_invalid' then raise exception 'TEST_FAIL offer newline: %', v_res; end if;

  -- ── الرصيد ──
  select balance into v_bal0 from public.wa_message_wallet where tenant_user_id = v_own;
  update public.wa_message_wallet set balance = 5 where tenant_user_id = v_own;
  v_res := public.wa_campaign_create(v_tpl, jsonb_build_object('phones', v_phones), '{"offer":"خصم 10%"}');
  if v_res ->> 'error' <> 'insufficient_balance' or (v_res ->> 'units_needed')::int <> 6 then
    raise exception 'TEST_FAIL balance check: %', v_res; end if;
  update public.wa_message_wallet set balance = v_bal0 where tenant_user_id = v_own;

  -- ── الإنشاء ──
  v_res := public.wa_campaign_create(v_tpl, jsonb_build_object('phones', v_phones), '{"offer":"خصم 10%"}', 'حملة اختبار');
  if not (v_res ->> 'ok')::boolean or (v_res ->> 'count')::int <> 3 then
    raise exception 'TEST_FAIL create: %', v_res; end if;
  v_camp := (v_res ->> 'campaign_id')::uuid;
  if (public.wa_campaign_create(v_tpl, '{}'::jsonb, '{"offer":"x"}') ->> 'error') <> 'campaign_running' then
    raise exception 'TEST_FAIL two running campaigns'; end if;

  -- ── الحجز للإرسال (كخادم) ──
  perform set_config('request.jwt.claims', json_build_object('role', 'service_role')::text, true);
  -- 23:30 بغداد = 20:30 UTC: لا إرسال ليلاً
  select count(*) into v_n from public.wa_campaign_claim_batch(20, date_trunc('day', now()) + interval '20 hours 30 minutes');
  if v_n <> 0 then raise exception 'TEST_FAIL sent at night'; end if;

  -- من أوقف بعد الإنشاء يُترك
  insert into public.wa_recipient_consent (tenant_user_id, phone_key, status, source)
  values (v_own, public.wa_phone_key(v_first), 'opted_out', 'customer_reply')
  on conflict (tenant_user_id, phone_key) do update set status = 'opted_out', source = 'customer_reply';

  -- 12:00 بغداد = 09:00 UTC
  select array_agg(recipient_id order by recipient_id) into v_ids
  from public.wa_campaign_claim_batch(20, date_trunc('day', now()) + interval '9 hours');
  if cardinality(v_ids) <> 2 then raise exception 'TEST_FAIL claim count %', cardinality(v_ids); end if;
  if (select status from public.wa_campaign_recipients
      where campaign_id = v_camp and phone_key = public.wa_phone_key(v_first)) <> 'skipped' then
    raise exception 'TEST_FAIL opted-out after create was claimed'; end if;
  if (select status from public.wa_campaigns where id = v_camp) <> 'sending' then
    raise exception 'TEST_FAIL campaign not sending'; end if;
  select count(*) into v_n from public.wa_campaign_claim_batch(20, date_trunc('day', now()) + interval '9 hours');
  if v_n <> 0 then raise exception 'TEST_FAIL claimed twice'; end if;

  -- ── النتيجة + الوحدة الثانية ──
  insert into public.whatsapp_message_logs (tenant_user_id, template_key, to_phone, status, idempotency_key)
  values (v_own, 'marketing_campaign', '000', 'sent',
          (select send_key from public.wa_campaign_recipients where id = v_ids[1]))
  returning id into v_log;
  perform public.wa_campaign_mark(v_ids[1], 'sent', v_log, null);
  select balance into v_bal from public.wa_message_wallet where tenant_user_id = v_own;
  v_res := public.wa_campaign_charge_extra(v_ids[1]);
  if not (v_res ->> 'ok')::boolean then raise exception 'TEST_FAIL charge extra: %', v_res; end if;
  if (select balance from public.wa_message_wallet where tenant_user_id = v_own) <> v_bal - 1 then
    raise exception 'TEST_FAIL extra unit not taken'; end if;
  if not coalesce((public.wa_campaign_charge_extra(v_ids[1]) ->> 'duplicate')::boolean, false)
     or (select balance from public.wa_message_wallet where tenant_user_id = v_own) <> v_bal - 1 then
    raise exception 'TEST_FAIL extra charged twice'; end if;

  perform public.wa_campaign_mark(v_ids[2], 'retry', null, 'timeout');
  if (select status from public.wa_campaign_recipients where id = v_ids[2]) <> 'queued' then
    raise exception 'TEST_FAIL retry not requeued'; end if;

  -- ميتا أفشلت الرسالة بعد قبولها → تعود الوحدة الثانية مرة واحدة
  update public.whatsapp_message_logs set status = 'failed' where id = v_log;
  if public.wa_campaign_settle_extra() <> 1 or public.wa_campaign_settle_extra() <> 0 then
    raise exception 'TEST_FAIL settle extra count'; end if;
  if (select balance from public.wa_message_wallet where tenant_user_id = v_own) <> v_bal then
    raise exception 'TEST_FAIL extra unit not refunded'; end if;

  -- مشكلة دفع المحل توقف الحملة مؤقتاً
  select array_agg(recipient_id) into v_ids
  from public.wa_campaign_claim_batch(20, date_trunc('day', now()) + interval '9 hours');
  perform public.wa_campaign_mark(v_ids[1], 'failed', null, '131042');
  if (select status || ':' || pause_reason from public.wa_campaigns where id = v_camp) <> 'done:payment_issue'
     and (select status from public.wa_campaigns where id = v_camp) <> 'paused' then
    raise exception 'TEST_FAIL payment issue did not pause: %',
      (select status || ':' || coalesce(pause_reason, '') from public.wa_campaigns where id = v_camp); end if;

  if (select sent + failed + skipped from public.wa_campaigns where id = v_camp) <> 3 then
    raise exception 'TEST_FAIL counters %', (select row(sent, failed, skipped) from public.wa_campaigns where id = v_camp); end if;

  -- ── الإيقاف من المالك ──
  perform set_config('request.jwt.claims', json_build_object('sub', v_own, 'role', 'authenticated')::text, true);
  update public.wa_campaigns set status = 'paused', finished_at = null where id = v_camp;
  update public.wa_campaign_recipients set status = 'queued' where id = v_ids[1];
  v_res := public.wa_campaign_cancel(v_camp);
  if not (v_res ->> 'ok')::boolean or (select status from public.wa_campaigns where id = v_camp) <> 'cancelled' then
    raise exception 'TEST_FAIL cancel: %', v_res; end if;
  if exists (select 1 from public.wa_campaign_recipients where campaign_id = v_camp and status = 'queued') then
    raise exception 'TEST_FAIL queued left after cancel'; end if;

  -- محل آخر لا يرى حملة هذا المحل
  perform set_config('request.jwt.claims', json_build_object('sub', v_shared, 'role', 'authenticated')::text, true);
  if (public.wa_campaign_cancel(v_camp) ->> 'ok')::boolean then
    raise exception 'TEST_FAIL other shop cancelled campaign'; end if;

  raise exception 'TEST_OK';
end;
$test$;
