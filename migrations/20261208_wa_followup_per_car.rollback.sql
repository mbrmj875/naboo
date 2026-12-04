/* تراجع 20261208_wa_followup_per_car.sql — يعيد دالة الحجز القديمة (4 معاملات) كما كانت. */
drop function if exists public.wa_followup_card_info(text, text);
drop function if exists public.wa_followup_due_preview(integer, text);
drop function if exists public.wa_followup_override_set(text, jsonb, text);
drop function if exists public.wa_followup_schedule_job(text, text, jsonb, timestamptz, text, jsonb, text, timestamptz);
drop function if exists public.wa_followup_override_apply(uuid, text, text, jsonb);
drop table if exists public.wa_oil_followup_overrides;
drop function if exists public.wa_followup_valid_delay(integer, text);
drop index if exists public.wa_oil_followup_jobs_plate_idx;
alter table public.wa_oil_followup_jobs drop column if exists plate_key, drop column if exists visit_at;

create or replace function public.wa_followup_schedule_job(p_order_ref text, p_phone text, p_payload jsonb DEFAULT '{}'::jsonb, p_saved_at timestamp with time zone DEFAULT now())
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_tenant uuid := auth.uid();
  v_rule public.wa_oil_followup_rules%rowtype;
  v_due timestamptz;
  v_id uuid;
  v_idem text;
  v_phone text;
begin
  if v_tenant is null then
    raise exception 'not_authenticated';
  end if;
  v_phone := trim(coalesce(p_phone, ''));
  if length(v_phone) < 8 then
    return null;
  end if;
  if trim(coalesce(p_order_ref, '')) = '' then
    return null;
  end if;

  select * into v_rule from public.wa_oil_followup_rules
  where tenant_user_id = v_tenant;
  if not found or v_rule.enabled is not true then
    return null;
  end if;

  v_due := public.wa_followup_compute_due_at(
    coalesce(p_saved_at, now()),
    v_rule.delay_value,
    v_rule.delay_unit,
    v_rule.quiet_hours
  );
  v_idem := 'followup:' || v_tenant::text || ':' || trim(p_order_ref);

  update public.wa_oil_followup_jobs
  set
    customer_phone = v_phone,
    due_at = v_due,
    payload = coalesce(p_payload, '{}'::jsonb),
    status = 'queued',
    last_error = null,
    updated_at = now()
  where tenant_user_id = v_tenant
    and order_ref = trim(p_order_ref)
    and status in ('queued', 'sending')
  returning id into v_id;

  if v_id is not null then
    return v_id;
  end if;

  insert into public.wa_oil_followup_jobs (
    tenant_user_id, order_ref, customer_phone, due_at, status,
    payload, idempotency_key
  ) values (
    v_tenant, trim(p_order_ref), v_phone, v_due, 'queued',
    coalesce(p_payload, '{}'::jsonb), v_idem
  )
  returning id into v_id;

  return v_id;
exception
  when unique_violation then
    select id into v_id from public.wa_oil_followup_jobs
    where tenant_user_id = v_tenant
      and order_ref = trim(p_order_ref)
      and status in ('queued', 'sending')
    limit 1;
    return v_id;
end;
$function$;
grant execute on function public.wa_followup_schedule_job(text, text, jsonb, timestamptz) to authenticated;

create or replace function ops_private.check_wa_followup()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_bad int;
begin
  select count(*) into v_bad from public.wa_oil_followup_jobs
  where status = 'queued' and due_at < now() - interval '30 minutes';
  perform ops_private.ping('wa-followup-stuck', v_bad > 0);
end; $function$;
