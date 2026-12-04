/*
  التذكير المخصص لكل سيارة من بطاقة الغيار — docs/specs/whatsapp_messages_hub_plan_ar.md §5.

  1. جدول wa_oil_followup_overrides: مدة خاصة (أو «بلا تذكير») لكل سيارة (اللوحة) في المحل،
     تُستعمل تلقائياً في زياراتها القادمة. الكتابة فقط عبر الدوال.
  2. wa_followup_schedule_job تأخذ اللوحة ووقت الزيارة وتعديل المدة (اختيارية كلها؛
     التطبيق القديم بلا هذه المعاملات يبقى على قاعدة المحل كما كان).
     - زيارة أحدث لنفس السيارة تلغي التذكير المحجوز لزيارتها الأقدم (فلا يصل تذكيران).
     - تصحيح بطاقة قديمة لا يلغي تذكير زيارة أحدث، ولا يُحجز له تذكير جديد.
     - زبون طلب الإيقاف بنفسه لا يُحجز له شيء (حماية على السيرفر لا تعتمد على التطبيق).
  3. wa_followup_card_info / wa_followup_due_preview: النافذة في البطاقة تعرض التاريخ
     المحسوب بنفس دالة الحجز (wa_followup_compute_due_at) لا بحساب ثانٍ في التطبيق.
*/

-- ── الأعمدة الجديدة في التذكيرات ──────────────────────────────────────────────
alter table public.wa_oil_followup_jobs
  add column if not exists plate_key text,
  add column if not exists visit_at timestamptz;

create index if not exists wa_oil_followup_jobs_plate_idx
  on public.wa_oil_followup_jobs (tenant_user_id, plate_key)
  where plate_key is not null and status in ('queued', 'sending');

-- ── المدة المسموحة لسيارة واحدة ───────────────────────────────────────────────
create or replace function public.wa_followup_valid_delay(p_value integer, p_unit text)
returns boolean
language sql
immutable
set search_path to 'public'
as $function$
  select case p_unit
    when 'day' then p_value between 1 and 730
    when 'week' then p_value between 1 and 104
    when 'month' then p_value between 1 and 24
    else false
  end;
$function$;

-- ── جدول مدة كل سيارة ──────────────────────────────────────────────────────────
create table if not exists public.wa_oil_followup_overrides (
  tenant_user_id uuid not null references auth.users (id) on delete cascade,
  plate_key text not null check (length(plate_key) between 2 and 40),
  plate_display text check (plate_display is null or length(plate_display) <= 60),
  mode text not null check (mode in ('custom', 'off')),
  delay_value integer,
  delay_unit text,
  updated_at timestamptz not null default now(),
  primary key (tenant_user_id, plate_key),
  constraint wa_oil_followup_overrides_delay_chk check (
    (mode = 'off' and delay_value is null and delay_unit is null)
    or (mode = 'custom' and public.wa_followup_valid_delay(delay_value, delay_unit))
  )
);

alter table public.wa_oil_followup_overrides enable row level security;

drop policy if exists wa_oil_followup_overrides_select_own on public.wa_oil_followup_overrides;
create policy wa_oil_followup_overrides_select_own
  on public.wa_oil_followup_overrides
  for select to authenticated
  using (tenant_user_id = (select auth.uid()));

revoke all on public.wa_oil_followup_overrides from anon, authenticated;
grant select on public.wa_oil_followup_overrides to authenticated;

/*
  p_override (jsonb):
    {"mode":"default"}                         → تُحذف مدة السيارة فتعود لمدة المحل
    {"mode":"custom","value":2,"unit":"month"} → مدة خاصة
    {"mode":"off"}                             → بلا تذكير لهذه السيارة
  أي قيمة غير صالحة ترفع خطأ (التطبيق لا يرسل إلا هذه الأشكال).
*/
create or replace function public.wa_followup_override_apply(
  p_tenant uuid,
  p_plate_key text,
  p_plate_display text,
  p_override jsonb
)
returns void
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_mode text := p_override ->> 'mode';
  v_value integer;
  v_unit text;
begin
  if p_tenant is null or coalesce(trim(p_plate_key), '') = '' or p_override is null then
    return;
  end if;
  if v_mode = 'default' then
    delete from public.wa_oil_followup_overrides
    where tenant_user_id = p_tenant and plate_key = trim(p_plate_key);
    return;
  end if;
  if v_mode = 'custom' then
    v_value := (p_override ->> 'value')::integer;
    v_unit := p_override ->> 'unit';
    if not coalesce(public.wa_followup_valid_delay(v_value, v_unit), false) then
      raise exception 'invalid_followup_delay';
    end if;
  elsif v_mode is distinct from 'off' then
    raise exception 'invalid_followup_override';
  end if;

  insert into public.wa_oil_followup_overrides as o (
    tenant_user_id, plate_key, plate_display, mode, delay_value, delay_unit
  ) values (
    p_tenant, trim(p_plate_key), nullif(left(trim(coalesce(p_plate_display, '')), 60), ''),
    v_mode, v_value, v_unit
  )
  on conflict (tenant_user_id, plate_key) do update
    set mode = excluded.mode,
        delay_value = excluded.delay_value,
        delay_unit = excluded.delay_unit,
        plate_display = coalesce(excluded.plate_display, o.plate_display),
        updated_at = now();
end;
$function$;

revoke all on function public.wa_followup_override_apply(uuid, text, text, jsonb) from public, anon, authenticated;

-- تعديل مدة سيارة من صفحة التذكير (بلا بطاقة). يعيد حساب تذكيرها المحجوز إن وُجد.
create or replace function public.wa_followup_override_set(
  p_plate_key text,
  p_override jsonb,
  p_plate_display text default null
)
returns void
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_tenant uuid := auth.uid();
  v_rule public.wa_oil_followup_rules%rowtype;
  v_ov public.wa_oil_followup_overrides%rowtype;
  v_job record;
begin
  if v_tenant is null then
    raise exception 'not_authenticated';
  end if;
  perform public.wa_followup_override_apply(v_tenant, p_plate_key, p_plate_display, p_override);

  select * into v_rule from public.wa_oil_followup_rules where tenant_user_id = v_tenant;
  select * into v_ov from public.wa_oil_followup_overrides
  where tenant_user_id = v_tenant and plate_key = trim(p_plate_key);

  for v_job in
    select id, visit_at, created_at from public.wa_oil_followup_jobs
    where tenant_user_id = v_tenant and plate_key = trim(p_plate_key) and status = 'queued'
  loop
    if v_ov.mode = 'off' then
      update public.wa_oil_followup_jobs
      set status = 'cancelled', last_error = 'car_off', updated_at = now()
      where id = v_job.id;
    elsif v_rule.tenant_user_id is not null then
      update public.wa_oil_followup_jobs
      set due_at = public.wa_followup_compute_due_at(
            coalesce(v_job.visit_at, v_job.created_at),
            coalesce(v_ov.delay_value, v_rule.delay_value),
            coalesce(v_ov.delay_unit, v_rule.delay_unit),
            v_rule.quiet_hours),
          updated_at = now()
      where id = v_job.id;
    end if;
  end loop;
end;
$function$;

revoke all on function public.wa_followup_override_set(text, jsonb, text) from public, anon;
grant execute on function public.wa_followup_override_set(text, jsonb, text) to authenticated;

-- ── الحجز ───────────────────────────────────────────────────────────────────
drop function if exists public.wa_followup_schedule_job(text, text, jsonb, timestamptz);

create or replace function public.wa_followup_schedule_job(
  p_order_ref text,
  p_phone text,
  p_payload jsonb default '{}'::jsonb,
  p_saved_at timestamptz default now(),
  p_plate_key text default null,
  p_override jsonb default null,
  p_plate_display text default null,
  p_visit_at timestamptz default null
)
returns uuid
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_tenant uuid := auth.uid();
  v_rule public.wa_oil_followup_rules%rowtype;
  v_ov public.wa_oil_followup_overrides%rowtype;
  v_due timestamptz;
  v_id uuid;
  v_idem text;
  v_phone text;
  v_ref text := trim(coalesce(p_order_ref, ''));
  v_plate text := nullif(trim(coalesce(p_plate_key, '')), '');
  v_visit timestamptz := coalesce(p_visit_at, p_saved_at, now());
  v_value integer;
  v_unit text;
begin
  if v_tenant is null then
    raise exception 'not_authenticated';
  end if;
  v_phone := trim(coalesce(p_phone, ''));
  if length(v_phone) < 8 or v_ref = '' then
    return null;
  end if;

  -- اختيار الموظف في البطاقة يُحفظ للسيارة حتى لو كان التذكير متوقفاً في المحل.
  if v_plate is not null and p_override is not null then
    perform public.wa_followup_override_apply(v_tenant, v_plate, p_plate_display, p_override);
  end if;

  select * into v_rule from public.wa_oil_followup_rules
  where tenant_user_id = v_tenant;
  if not found or v_rule.enabled is not true then
    return null;
  end if;

  -- زبون طلب الإيقاف بنفسه.
  if exists (
    select 1 from public.wa_recipient_consent
    where tenant_user_id = v_tenant
      and phone_key = public.wa_phone_key(v_phone)
      and status = 'opted_out'
  ) then
    update public.wa_oil_followup_jobs
    set status = 'cancelled', last_error = 'opted_out', updated_at = now()
    where tenant_user_id = v_tenant and order_ref = v_ref and status = 'queued';
    return null;
  end if;

  v_value := v_rule.delay_value;
  v_unit := v_rule.delay_unit;
  if v_plate is not null then
    select * into v_ov from public.wa_oil_followup_overrides
    where tenant_user_id = v_tenant and plate_key = v_plate;
    if found then
      if v_ov.mode = 'off' then
        update public.wa_oil_followup_jobs
        set status = 'cancelled', last_error = 'car_off', updated_at = now()
        where tenant_user_id = v_tenant and status = 'queued'
          and (order_ref = v_ref or plate_key = v_plate);
        return null;
      end if;
      v_value := v_ov.delay_value;
      v_unit := v_ov.delay_unit;
    end if;

    -- تصحيح بطاقة قديمة: لسيارتها زيارة أحدث محجوز تذكيرها → لا شيء لهذه.
    if exists (
      select 1 from public.wa_oil_followup_jobs
      where tenant_user_id = v_tenant and plate_key = v_plate
        and order_ref <> v_ref and status in ('queued', 'sending')
        and coalesce(visit_at, created_at) > v_visit
    ) then
      update public.wa_oil_followup_jobs
      set status = 'cancelled', last_error = 'superseded', updated_at = now()
      where tenant_user_id = v_tenant and order_ref = v_ref and status = 'queued';
      return null;
    end if;
  end if;

  v_due := public.wa_followup_compute_due_at(
    coalesce(p_saved_at, now()), v_value, v_unit, v_rule.quiet_hours
  );
  v_idem := 'followup:' || v_tenant::text || ':' || v_ref;

  update public.wa_oil_followup_jobs
  set
    customer_phone = v_phone,
    due_at = v_due,
    payload = coalesce(p_payload, '{}'::jsonb),
    plate_key = coalesce(v_plate, plate_key),
    visit_at = coalesce(p_visit_at, visit_at),
    status = 'queued',
    last_error = null,
    updated_at = now()
  where tenant_user_id = v_tenant
    and order_ref = v_ref
    and status in ('queued', 'sending')
  returning id into v_id;

  if v_id is null then
    begin
      insert into public.wa_oil_followup_jobs (
        tenant_user_id, order_ref, customer_phone, due_at, status,
        payload, idempotency_key, plate_key, visit_at
      ) values (
        v_tenant, v_ref, v_phone, v_due, 'queued',
        coalesce(p_payload, '{}'::jsonb), v_idem, v_plate, p_visit_at
      )
      returning id into v_id;
    exception when unique_violation then
      select id into v_id from public.wa_oil_followup_jobs
      where tenant_user_id = v_tenant and order_ref = v_ref
        and status in ('queued', 'sending')
      limit 1;
    end;
  end if;

  -- زيارة أحدث لنفس السيارة تلغي تذكير الزيارة الأقدم.
  if v_plate is not null then
    update public.wa_oil_followup_jobs
    set status = 'cancelled', last_error = 'superseded', updated_at = now()
    where tenant_user_id = v_tenant and plate_key = v_plate
      and order_ref <> v_ref and status = 'queued'
      and coalesce(visit_at, created_at) <= v_visit;
  end if;

  return v_id;
end;
$function$;

revoke all on function public.wa_followup_schedule_job(text, text, jsonb, timestamptz, text, jsonb, text, timestamptz) from public, anon;
grant execute on function public.wa_followup_schedule_job(text, text, jsonb, timestamptz, text, jsonb, text, timestamptz) to authenticated;

-- ── ما تعرضه البطاقة ─────────────────────────────────────────────────────────
-- التاريخ الفعلي لمدة ما لو حُفظت البطاقة الآن (نفس دالة الحجز وساعات هدوء المحل).
create or replace function public.wa_followup_due_preview(p_value integer, p_unit text)
returns timestamptz
language plpgsql
stable
security definer
set search_path to 'public'
as $function$
declare
  v_tenant uuid := auth.uid();
  v_quiet boolean;
begin
  if v_tenant is null then
    raise exception 'not_authenticated';
  end if;
  select quiet_hours into v_quiet from public.wa_oil_followup_rules where tenant_user_id = v_tenant;
  if p_unit not in ('hour', 'day', 'week', 'month', 'year') or coalesce(p_value, 0) < 1 then
    return null;
  end if;
  return public.wa_followup_compute_due_at(now(), p_value, p_unit, coalesce(v_quiet, true));
end;
$function$;

revoke all on function public.wa_followup_due_preview(integer, text) from public, anon;
grant execute on function public.wa_followup_due_preview(integer, text) to authenticated;

/*
  كل ما يحتاجه سطر التذكير في البطاقة بطلب واحد:
  {enabled, rule:{value,unit}, rule_due, override:{mode,value,unit}|null, override_due, opted_out}
*/
create or replace function public.wa_followup_card_info(
  p_plate_key text default null,
  p_phone text default null
)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'public'
as $function$
declare
  v_tenant uuid := auth.uid();
  v_rule public.wa_oil_followup_rules%rowtype;
  v_ov public.wa_oil_followup_overrides%rowtype;
  v_has_ov boolean := false;
  v_key text := public.wa_phone_key(p_phone);
  v_opted boolean := false;
begin
  if v_tenant is null then
    raise exception 'not_authenticated';
  end if;
  select * into v_rule from public.wa_oil_followup_rules where tenant_user_id = v_tenant;
  if nullif(trim(coalesce(p_plate_key, '')), '') is not null then
    select * into v_ov from public.wa_oil_followup_overrides
    where tenant_user_id = v_tenant and plate_key = trim(p_plate_key);
    v_has_ov := found;
  end if;
  if length(v_key) >= 8 then
    v_opted := exists (
      select 1 from public.wa_recipient_consent
      where tenant_user_id = v_tenant and phone_key = v_key
        and status = 'opted_out' and source = 'customer_reply'
    );
  end if;

  return jsonb_build_object(
    'enabled', coalesce(v_rule.enabled, false),
    'rule', case when v_rule.tenant_user_id is null then null
      else jsonb_build_object('value', v_rule.delay_value, 'unit', v_rule.delay_unit) end,
    'rule_due', case when v_rule.tenant_user_id is null then null
      else public.wa_followup_compute_due_at(now(), v_rule.delay_value, v_rule.delay_unit, v_rule.quiet_hours) end,
    'override', case when not v_has_ov then null
      else jsonb_build_object('mode', v_ov.mode, 'value', v_ov.delay_value, 'unit', v_ov.delay_unit) end,
    'override_due', case when not v_has_ov or v_ov.mode <> 'custom' then null
      else public.wa_followup_compute_due_at(now(), v_ov.delay_value, v_ov.delay_unit, coalesce(v_rule.quiet_hours, true)) end,
    'opted_out', v_opted
  );
end;
$function$;

revoke all on function public.wa_followup_card_info(text, text) from public, anon;
grant execute on function public.wa_followup_card_info(text, text) to authenticated;

-- ── المراقبة: بطاقات فيها زيت أُرسلت ولم يُحجز لها تذكير ─────────────────────────
/*
  عطل 17 تشرين الثاني – 4 كانون الأول بقي 17 يوماً بلا تنبيه لأن الفحص كان يرى التذكيرات
  العالقة فقط، لا الغائبة. الآن: في آخر 6 ساعات، لمحل مفعّل التذكير، بطاقة غيار فيها زيت
  أُرسلت قبل أكثر من ساعة ولا تذكير لها (بأي حالة) — إن غاب 3 فأكثر وكانوا نصف البطاقات
  أو أكثر → نفس تنبيه wa-followup-stuck. (زبون «بلا تذكير» أو طلب الإيقاف حالات فردية لا
  تبلغ النصف؛ العطل الحقيقي يُسقط كل البطاقات.)
*/
create or replace function ops_private.check_wa_followup()
returns void
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_stuck int;
  v_cards int;
  v_missing int;
begin
  select count(*) into v_stuck from public.wa_oil_followup_jobs
  where status = 'queued' and due_at < now() - interval '30 minutes';

  select count(*),
         count(*) filter (where not exists (
           select 1 from public.wa_oil_followup_jobs j
           where j.tenant_user_id = l.tenant_user_id and j.order_ref = l.order_ref))
    into v_cards, v_missing
  from public.whatsapp_message_logs l
  join public.wa_oil_followup_rules r
    on r.tenant_user_id = l.tenant_user_id and r.enabled
  where l.template_key = 'oil_change_card'
    and l.idempotency_key like 'oil_card:%'
    and l.idempotency_key not like '%:resend:%'
    and l.created_at between now() - interval '6 hours' and now() - interval '1 hour'
    and l.created_at > r.updated_at
    and coalesce(nullif(l.card_payload ->> 'oil_brand', ''),
                 nullif(l.card_payload ->> 'oil_grade', ''),
                 nullif(l.card_payload ->> 'oil_size', '')) is not null;

  perform ops_private.ping(
    'wa-followup-stuck',
    v_stuck > 0 or (v_missing >= 3 and v_missing * 2 >= v_cards)
  );
end;
$function$;
