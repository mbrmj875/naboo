/*
  اختبار 20261206_wa_oil_card_settings.sql — لا يترك أثراً: كل كتابة داخل كتلة تُلغى في النهاية.
*/
do $test$
declare
  v_tenant uuid;
  v_row public.tenant_whatsapp_templates%rowtype;
begin
  if has_table_privilege('anon', 'public.wa_oil_card_settings', 'select') then
    raise exception 'TEST_FAIL anon can read card settings';
  end if;
  if has_table_privilege('authenticated', 'public.wa_oil_card_settings', 'delete') then
    raise exception 'TEST_FAIL authenticated can delete card settings';
  end if;

  select id into v_tenant from auth.users limit 1;

  -- مفتاح سطر غير معروف يُرفض
  begin
    insert into public.wa_oil_card_settings (tenant_user_id, hidden_fields)
    values (v_tenant, array['salary']);
    raise exception 'TEST_FAIL unknown hidden field accepted';
  exception when check_violation then null;
  end;

  -- المشغّل: إدراج pending ثم approved ثم rejected
  insert into public.tenant_whatsapp_templates
    (tenant_user_id, provider, template_key, template_name, language, category, status)
  values (v_tenant, 'cloud_api', 'test', 'zz_stamp_test', 'ar', 'utility', 'pending')
  returning * into v_row;
  if v_row.submitted_at is null or v_row.approved_at is not null then
    raise exception 'TEST_FAIL insert pending did not stamp submitted_at';
  end if;

  update public.tenant_whatsapp_templates set status = 'approved'
  where id = v_row.id returning * into v_row;
  if v_row.approved_at is null then
    raise exception 'TEST_FAIL approved_at not stamped';
  end if;

  update public.tenant_whatsapp_templates set last_error = 'x'
  where id = v_row.id;
  update public.tenant_whatsapp_templates set status = 'rejected'
  where id = v_row.id returning * into v_row;
  if v_row.rejected_at is null or v_row.approved_at is null then
    raise exception 'TEST_FAIL rejected_at not stamped or approved_at lost';
  end if;

  raise exception 'TEST_OK';
exception when others then
  if sqlerrm <> 'TEST_OK' then raise; end if;
  raise notice 'all wa_oil_card_settings tests passed';
end;
$test$;
