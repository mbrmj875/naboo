-- يُشغَّل بعد الترحيل. كل شيء داخل كتلة تنتهي بـ exception فلا يبقى أي أثر.
do $$
declare
  t uuid := (select user_id from tenant_whatsapp_gateways limit 1);
  o1 uuid := gen_random_uuid(); r1 uuid := gen_random_uuid();
  o2 uuid := gen_random_uuid(); r2 uuid := gen_random_uuid();
  o3 uuid := gen_random_uuid(); r3 uuid := gen_random_uuid();
  s1 text; s2 text; s3 text; e1 text;
begin
  -- 1) أصل سُوّي بإعادة الإرسال ثم فشلت الإعادة: يرجع failed بنفس الخطأ.
  insert into whatsapp_message_logs(id, tenant_user_id, channel, provider, template_key, to_phone, status, idempotency_key)
  values (o1, t, 'whatsapp', 'cloud_api', 'oil_change_card', '9647000000001', 'sent', 'test:o1:'||o1);
  insert into whatsapp_message_logs(id, tenant_user_id, channel, provider, template_key, to_phone, status, provider_message_id, idempotency_key, card_payload)
  values (r1, t, 'whatsapp', 'cloud_api', 'oil_change_card', '9647000000001', 'sent', 'wamid.test1', 'test:r1:'||r1, jsonb_build_object('original_log_id', o1::text));
  update whatsapp_message_logs set status = 'failed', error = '{"code":"131042"}' where id = r1;
  select status, error into s1, e1 from whatsapp_message_logs where id = o1;

  -- 2) أصل وصل فعلاً (له wamid): لا يُمس.
  insert into whatsapp_message_logs(id, tenant_user_id, channel, provider, template_key, to_phone, status, provider_message_id, idempotency_key)
  values (o2, t, 'whatsapp', 'cloud_api', 'oil_change_card', '9647000000002', 'delivered', 'wamid.orig2', 'test:o2:'||o2);
  insert into whatsapp_message_logs(id, tenant_user_id, channel, provider, template_key, to_phone, status, provider_message_id, idempotency_key, card_payload)
  values (r2, t, 'whatsapp', 'cloud_api', 'oil_change_card', '9647000000002', 'sent', 'wamid.test2', 'test:r2:'||r2, jsonb_build_object('original_log_id', o2::text));
  update whatsapp_message_logs set status = 'failed' where id = r2;
  select status into s2 from whatsapp_message_logs where id = o2;

  -- 3) الإعادة وصلت: الأصل يبقى sent.
  insert into whatsapp_message_logs(id, tenant_user_id, channel, provider, template_key, to_phone, status, idempotency_key)
  values (o3, t, 'whatsapp', 'cloud_api', 'oil_change_card', '9647000000003', 'sent', 'test:o3:'||o3);
  insert into whatsapp_message_logs(id, tenant_user_id, channel, provider, template_key, to_phone, status, provider_message_id, idempotency_key, card_payload)
  values (r3, t, 'whatsapp', 'cloud_api', 'oil_change_card', '9647000000003', 'sent', 'wamid.test3', 'test:r3:'||r3, jsonb_build_object('original_log_id', o3::text));
  update whatsapp_message_logs set status = 'delivered' where id = r3;
  select status into s3 from whatsapp_message_logs where id = o3;

  raise exception 'RESULT case1=% err=% | case2=% | case3=%', s1, e1, s2, s3;
end $$;
