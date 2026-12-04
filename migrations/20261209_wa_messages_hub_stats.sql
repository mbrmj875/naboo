/*
  صفحة «رسائل واتساب» — docs/specs/whatsapp_messages_hub_plan_ar.md §4.
  أرقام كل قسم بطلب واحد، للمحل نفسه فقط (auth.uid())، قراءة فقط:
  {
    "days": 30,
    "logs": { "<template_key>": {"total":n, "ok":n, "failed":n}, ... },
    "followup": {"queued":n, "next_due":ts|null, "sent":n, "failed":n, "overrides":n}
  }
  ok = sent/delivered/read، failed = failed/rejected (البطاقة المرفوضة كصورة قد تُرسل نصاً بعدها
  فتظهر سطراً ناجحاً آخر).
*/
create or replace function public.wa_messages_hub_stats(p_days integer default 30)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'public'
as $function$
declare
  v_tenant uuid := auth.uid();
  v_since timestamptz := now() - make_interval(days => least(greatest(coalesce(p_days, 30), 1), 365));
  v_logs jsonb;
  v_fu jsonb;
begin
  if v_tenant is null then
    raise exception 'not_authenticated';
  end if;

  select coalesce(jsonb_object_agg(template_key, jsonb_build_object(
           'total', total, 'ok', ok, 'failed', failed)), '{}'::jsonb)
    into v_logs
  from (
    select coalesce(template_key, 'other') as template_key,
           count(*) as total,
           count(*) filter (where status in ('sent', 'delivered', 'read')) as ok,
           count(*) filter (where status in ('failed', 'rejected')) as failed
    from public.whatsapp_message_logs
    where tenant_user_id = v_tenant and created_at >= v_since
    group by 1
  ) s;

  select jsonb_build_object(
    'queued', count(*) filter (where status = 'queued'),
    'next_due', min(due_at) filter (where status = 'queued'),
    'sent', count(*) filter (where status = 'sent' and updated_at >= v_since),
    'failed', count(*) filter (where status = 'failed' and updated_at >= v_since),
    'overrides', (select count(*) from public.wa_oil_followup_overrides o where o.tenant_user_id = v_tenant)
  ) into v_fu
  from public.wa_oil_followup_jobs
  where tenant_user_id = v_tenant;

  return jsonb_build_object('days', extract(day from now() - v_since)::int, 'logs', v_logs, 'followup', v_fu);
end;
$function$;

revoke all on function public.wa_messages_hub_stats(integer) from public, anon;
grant execute on function public.wa_messages_hub_stats(integer) to authenticated;
