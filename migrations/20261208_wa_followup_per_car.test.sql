/*
  اختبار 20261208_wa_followup_per_car.sql — لا يترك أثراً: كل كتابة داخل كتلة تُلغى في النهاية
  (TEST_OK في النهاية تعني نجاح كل الفحوص).
  يعمل باسم أول محل له قاعدة تذكير، ويغيّر قاعدته مؤقتاً داخل الكتلة.
*/
do $test$
declare
  v_tenant uuid;
  v_id uuid;
  v_id2 uuid;
  v_job public.wa_oil_followup_jobs%rowtype;
  v_info jsonb;
  v_phone text := '07999000111';
  v_plate text := 'zztest123';
begin
  if has_table_privilege('anon', 'public.wa_oil_followup_overrides', 'select') then
    raise exception 'TEST_FAIL anon can read overrides';
  end if;
  if has_table_privilege('authenticated', 'public.wa_oil_followup_overrides', 'insert') then
    raise exception 'TEST_FAIL authenticated can write overrides directly';
  end if;
  if has_function_privilege('authenticated',
      'public.wa_followup_override_apply(uuid, text, text, jsonb)', 'execute') then
    raise exception 'TEST_FAIL override_apply callable by clients';
  end if;

  select tenant_user_id into v_tenant from public.wa_oil_followup_rules limit 1;
  perform set_config('request.jwt.claims', json_build_object('sub', v_tenant, 'role', 'authenticated')::text, true);
  if auth.uid() is distinct from v_tenant then
    raise exception 'TEST_FAIL could not act as tenant';
  end if;

  update public.wa_oil_followup_rules
  set enabled = true, delay_value = 1, delay_unit = 'month', quiet_hours = true
  where tenant_user_id = v_tenant;
  delete from public.wa_recipient_consent
  where tenant_user_id = v_tenant and phone_key = public.wa_phone_key(v_phone);
  delete from public.wa_oil_followup_jobs
  where tenant_user_id = v_tenant and order_ref like 'zz%';

  -- 1) تطبيق قديم (4 معاملات بالاسم) → قاعدة المحل: 31/1 + شهر = 28/2 10:00 بغداد
  v_id := public.wa_followup_schedule_job(
    p_order_ref => 'zz0', p_phone => v_phone, p_payload => '{}'::jsonb,
    p_saved_at => '2026-01-31 10:00+03');
  select * into v_job from public.wa_oil_followup_jobs where id = v_id;
  if v_job.due_at <> '2026-02-28 10:00+03'::timestamptz or v_job.plate_key is not null then
    raise exception 'TEST_FAIL legacy call due=% plate=%', v_job.due_at, v_job.plate_key;
  end if;

  -- 2) مدة خاصة للسيارة: 10 أيام، ومنتصف الليل يُؤجَّل للثامنة صباحاً
  v_id := public.wa_followup_schedule_job('zz1', v_phone, '{}'::jsonb,
    '2026-01-10 00:00+03', v_plate, '{"mode":"custom","value":10,"unit":"day"}', '12345 البصرة',
    '2026-01-10 00:00+03');
  select * into v_job from public.wa_oil_followup_jobs where id = v_id;
  if v_job.due_at <> '2026-01-20 08:00+03'::timestamptz then
    raise exception 'TEST_FAIL custom 10 days + quiet hours due=%', v_job.due_at;
  end if;
  if not exists (select 1 from public.wa_oil_followup_overrides
      where tenant_user_id = v_tenant and plate_key = v_plate and mode = 'custom'
        and delay_value = 10 and delay_unit = 'day' and plate_display = '12345 البصرة') then
    raise exception 'TEST_FAIL override not saved';
  end if;

  -- 3) الزيارة القادمة بلا تعديل تأخذ مدة السيارة المحفوظة تلقائياً، وتلغي تذكير الزيارة الأقدم
  v_id2 := public.wa_followup_schedule_job('zz2', v_phone, '{}'::jsonb,
    '2026-03-01 12:00+03', v_plate, null, null, '2026-03-01 12:00+03');
  select * into v_job from public.wa_oil_followup_jobs where id = v_id2;
  if v_job.due_at <> '2026-03-11 12:00+03'::timestamptz then
    raise exception 'TEST_FAIL saved car period not reused due=%', v_job.due_at;
  end if;
  select * into v_job from public.wa_oil_followup_jobs where id = v_id;
  if v_job.status <> 'cancelled' or v_job.last_error <> 'superseded' then
    raise exception 'TEST_FAIL older visit not superseded status=%', v_job.status;
  end if;

  -- 4) تصحيح بطاقة الزيارة الأقدم لا يلغي تذكير الأحدث ولا يُحجز له جديد
  if public.wa_followup_schedule_job('zz1', v_phone, '{}'::jsonb,
      now(), v_plate, null, null, '2026-01-10 00:00+03') is not null then
    raise exception 'TEST_FAIL amend of older visit scheduled again';
  end if;
  if (select status from public.wa_oil_followup_jobs where id = v_id2) <> 'queued' then
    raise exception 'TEST_FAIL amend of older visit cancelled the newer one';
  end if;

  -- 5) الأسابيع والأشهر (حد نهاية الشهر)
  update public.wa_oil_followup_jobs set status = 'cancelled' where id = v_id2;
  v_id := public.wa_followup_schedule_job('zz3', v_phone, '{}'::jsonb,
    '2026-01-05 15:00+03', 'zzweek', '{"mode":"custom","value":2,"unit":"week"}');
  if (select due_at from public.wa_oil_followup_jobs where id = v_id) <> '2026-01-19 15:00+03'::timestamptz then
    raise exception 'TEST_FAIL 2 weeks';
  end if;
  v_id := public.wa_followup_schedule_job('zz4', v_phone, '{}'::jsonb,
    '2026-08-31 15:00+03', 'zzmonth', '{"mode":"custom","value":6,"unit":"month"}');
  if (select due_at from public.wa_oil_followup_jobs where id = v_id) <> '2027-02-28 15:00+03'::timestamptz then
    raise exception 'TEST_FAIL 6 months from 31 Aug';
  end if;

  -- 6) «بلا تذكير لهذا الزبون» يلغي المحجوز ولا يحجز
  if public.wa_followup_schedule_job('zz5', v_phone, '{}'::jsonb, now(), 'zzmonth', '{"mode":"off"}') is not null then
    raise exception 'TEST_FAIL off still scheduled';
  end if;
  if (select status from public.wa_oil_followup_jobs where id = v_id) <> 'cancelled' then
    raise exception 'TEST_FAIL off did not cancel queued job of the car';
  end if;

  -- 7) «الافتراضي» يحذف مدة السيارة فيعود لمدة المحل
  v_id := public.wa_followup_schedule_job('zz6', v_phone, '{}'::jsonb,
    '2026-01-31 10:00+03', 'zzmonth', '{"mode":"default"}');
  if exists (select 1 from public.wa_oil_followup_overrides where tenant_user_id = v_tenant and plate_key = 'zzmonth')
     or (select due_at from public.wa_oil_followup_jobs where id = v_id) <> '2026-02-28 10:00+03'::timestamptz then
    raise exception 'TEST_FAIL default did not return to shop rule';
  end if;

  -- 8) قيم مرفوضة
  begin
    perform public.wa_followup_schedule_job('zz7', v_phone, '{}'::jsonb, now(), 'zzbad', '{"mode":"custom","value":0,"unit":"day"}');
    raise exception 'TEST_FAIL zero days accepted';
  exception when raise_exception then
    if sqlerrm <> 'invalid_followup_delay' then raise; end if;
  end;
  begin
    perform public.wa_followup_schedule_job('zz7', v_phone, '{}'::jsonb, now(), 'zzbad', '{"mode":"custom","value":3,"unit":"year"}');
    raise exception 'TEST_FAIL year unit accepted';
  exception when raise_exception then
    if sqlerrm <> 'invalid_followup_delay' then raise; end if;
  end;

  -- 9) تعديل المدة من الصفحة يعيد حساب التذكير المحجوز
  v_id := public.wa_followup_schedule_job('zz8', v_phone, '{}'::jsonb,
    '2026-01-31 10:00+03', 'zzpage', null, null, '2026-01-31 10:00+03');
  perform public.wa_followup_override_set('zzpage', '{"mode":"custom","value":3,"unit":"day"}');
  if (select due_at from public.wa_oil_followup_jobs where id = v_id) <> '2026-02-03 10:00+03'::timestamptz then
    raise exception 'TEST_FAIL override_set did not reschedule';
  end if;

  -- 10) ما تعرضه البطاقة
  v_info := public.wa_followup_card_info('zzpage', v_phone);
  if (v_info ->> 'enabled')::boolean is not true
     or v_info -> 'rule' ->> 'unit' <> 'month'
     or v_info -> 'override' ->> 'mode' <> 'custom'
     or (v_info ->> 'override_due')::timestamptz
        <> public.wa_followup_compute_due_at(now(), 3, 'day', true)
     or (v_info ->> 'opted_out')::boolean then
    raise exception 'TEST_FAIL card_info %', v_info;
  end if;
  if public.wa_followup_due_preview(2, 'week') <> public.wa_followup_compute_due_at(now(), 2, 'week', true) then
    raise exception 'TEST_FAIL due_preview';
  end if;

  -- 11) زبون طلب الإيقاف بنفسه: لا حجز، والبطاقة تعرف ذلك
  insert into public.wa_recipient_consent (tenant_user_id, phone_key, status, source)
  values (v_tenant, public.wa_phone_key(v_phone), 'opted_out', 'customer_reply')
  on conflict (tenant_user_id, phone_key) do update set status = 'opted_out', source = 'customer_reply';
  if public.wa_followup_schedule_job('zz9', v_phone, '{}'::jsonb, now(), 'zzopt') is not null then
    raise exception 'TEST_FAIL opted-out customer scheduled';
  end if;
  if not (public.wa_followup_card_info(null, v_phone) ->> 'opted_out')::boolean then
    raise exception 'TEST_FAIL card_info opted_out';
  end if;

  -- 12) التذكير متوقف في المحل: لا حجز، لكن اختيار السيارة يُحفظ
  update public.wa_oil_followup_rules set enabled = false where tenant_user_id = v_tenant;
  delete from public.wa_recipient_consent where tenant_user_id = v_tenant and phone_key = public.wa_phone_key(v_phone);
  if public.wa_followup_schedule_job('zz10', v_phone, '{}'::jsonb, now(), 'zzoffshop', '{"mode":"custom","value":5,"unit":"day"}') is not null then
    raise exception 'TEST_FAIL scheduled while shop rule disabled';
  end if;
  if not exists (select 1 from public.wa_oil_followup_overrides where tenant_user_id = v_tenant and plate_key = 'zzoffshop') then
    raise exception 'TEST_FAIL override lost while shop rule disabled';
  end if;

  raise exception 'TEST_OK';
exception when others then
  if sqlerrm <> 'TEST_OK' then raise; end if;
  raise notice 'all wa_followup_per_car tests passed';
end;
$test$;
