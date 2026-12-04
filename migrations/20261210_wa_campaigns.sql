/*
  الرسائل الجماعية (ج1) — docs/specs/whatsapp_messages_hub_plan_ar.md §11–12.

  قرارات المالك (4 كانون الأول 2026):
  - للمحلات ذات رقمها الخاص فقط (cloud_api). رقم نابو المشترك لا يرسل تسويقاً.
  - وحدتان من المحفظة لكل رسالة: الأولى تخصمها البوابة كالعادة (تُسترد بالتسوية العامة عند الفشل)،
    والثانية wa_campaign_charge_extra بعد قبول ميتا بمفتاح «<مفتاح الإرسال>#mk»،
    وتُسترد بـ wa_campaign_settle_extra إن فشلت الرسالة بعدها.
  - القوالب: جاهزة من نابو (wa_campaign_ready_catalog) + يكتبها المحل؛ البوابة ترفعها لميتا (ج3).
  - الزبائن: من بطاقات المحل التي وصلت فعلاً (whatsapp_message_logs) — الكل / غائبون منذ /
    حسب السيارة / يدوي، وتُجمع. من أوقف (wa_recipient_consent.opted_out) لا يدخل أبداً.

  الإرسال نفسه على السيرفر (ج2): wa_campaign_claim_batch → البوابة → wa_campaign_mark.
  الكتابة كلها عبر الدوال؛ المحل يقرأ صفوفه فقط.
  الاختبار: 20261210_wa_campaigns.test.sql — الرجوع: 20261210_wa_campaigns.rollback.sql
*/

-- ── تطبيع اسم السيارة (كورولا / كورلا / كورله تبقى مختلفة لكن الهمزات والتاء المربوطة تتوحد) ──
create or replace function public.wa_campaign_car_key(p_car text)
returns text
language sql
immutable
set search_path to 'public'
as $function$
  select nullif(
    regexp_replace(
      translate(lower(trim(coalesce(p_car, ''))), 'أإآةىـ', 'اااهي'),
      '\s+', ' ', 'g'),
    '');
$function$;

-- ── القوالب الجاهزة من نابو ─────────────────────────────────────────────────
create table if not exists public.wa_campaign_ready_catalog (
  ready_key text primary key check (ready_key ~ '^[a-z_]{3,30}$'),
  title_ar text not null,
  body_ar text not null check (length(body_ar) between 10 and 900),
  sort_order integer not null default 0,
  active boolean not null default true
);

alter table public.wa_campaign_ready_catalog enable row level security;
drop policy if exists wa_campaign_ready_catalog_read on public.wa_campaign_ready_catalog;
create policy wa_campaign_ready_catalog_read on public.wa_campaign_ready_catalog
  for select to authenticated using (active);
revoke all on public.wa_campaign_ready_catalog from anon, authenticated;
grant select on public.wa_campaign_ready_catalog to authenticated;

insert into public.wa_campaign_ready_catalog (ready_key, title_ar, body_ar, sort_order) values
  ('offer', 'عرض خاص',
   E'مرحباً {الاسم}،\nعندنا عرض خاص لك في {المحل}:\n{العرض}\nننتظر زيارتك.', 10),
  ('miss_you', 'اشتقنا لك',
   E'مرحباً {الاسم}،\nمرّ وقت على آخر زيارة لسيارتك {السيارة} في {المحل}.\n{العرض}\nننتظرك.', 20),
  ('new_arrival', 'وصلنا جديد',
   E'مرحباً {الاسم}،\nوصل إلى {المحل}: {العرض}\nأهلاً بك في أي وقت.', 30),
  ('eid', 'تهنئة عيد',
   E'كل عام وأنتم بخير يا {الاسم}.\n{المحل} يهنئكم بالعيد ويتمنى لكم أياماً سعيدة.', 40)
on conflict (ready_key) do update
  set title_ar = excluded.title_ar, body_ar = excluded.body_ar, sort_order = excluded.sort_order;

-- ── قوالب المحل (الجاهزة بعد نسخها + التي يكتبها) ──────────────────────────────
create table if not exists public.wa_campaign_templates (
  id uuid primary key default gen_random_uuid(),
  tenant_user_id uuid not null references auth.users (id) on delete cascade,
  ready_key text references public.wa_campaign_ready_catalog (ready_key),
  title_ar text not null check (length(title_ar) between 1 and 60),
  body_ar text not null check (length(body_ar) between 10 and 900),
  meta_name text check (meta_name is null or meta_name ~ '^[a-z0-9_]{3,60}$'),
  status text not null default 'draft'
    check (status in ('draft', 'pending', 'approved', 'rejected', 'paused', 'disabled')),
  reject_reason text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  archived_at timestamptz
);

create unique index if not exists wa_campaign_templates_ready_uidx
  on public.wa_campaign_templates (tenant_user_id, ready_key)
  where ready_key is not null and archived_at is null;
create unique index if not exists wa_campaign_templates_meta_uidx
  on public.wa_campaign_templates (tenant_user_id, meta_name)
  where meta_name is not null;

alter table public.wa_campaign_templates enable row level security;
drop policy if exists wa_campaign_templates_select_own on public.wa_campaign_templates;
create policy wa_campaign_templates_select_own on public.wa_campaign_templates
  for select to authenticated using (tenant_user_id = (select auth.uid()));
revoke all on public.wa_campaign_templates from anon, authenticated;
grant select on public.wa_campaign_templates to authenticated;

-- ── الحملات والمستلمون ─────────────────────────────────────────────────────────
create table if not exists public.wa_campaigns (
  id uuid primary key default gen_random_uuid(),
  tenant_user_id uuid not null references auth.users (id) on delete cascade,
  template_id uuid not null references public.wa_campaign_templates (id),
  title_ar text not null check (length(title_ar) between 1 and 80),
  params jsonb not null default '{}'::jsonb,
  filters jsonb not null default '{}'::jsonb,
  units_per_message integer not null default 2 check (units_per_message between 1 and 5),
  status text not null default 'queued'
    check (status in ('queued', 'sending', 'paused', 'done', 'cancelled')),
  pause_reason text,
  total integer not null default 0,
  sent integer not null default 0,
  failed integer not null default 0,
  skipped integer not null default 0,
  created_at timestamptz not null default now(),
  started_at timestamptz,
  finished_at timestamptz,
  updated_at timestamptz not null default now()
);

create index if not exists wa_campaigns_tenant_idx
  on public.wa_campaigns (tenant_user_id, created_at desc);
create index if not exists wa_campaigns_active_idx
  on public.wa_campaigns (status) where status in ('queued', 'sending');

create table if not exists public.wa_campaign_recipients (
  id uuid primary key default gen_random_uuid(),
  campaign_id uuid not null references public.wa_campaigns (id) on delete cascade,
  tenant_user_id uuid not null references auth.users (id) on delete cascade,
  phone text not null,
  phone_key text not null check (phone_key ~ '^[0-9]{8,15}$'),
  customer_name text,
  car text,
  status text not null default 'queued'
    check (status in ('queued', 'sending', 'sent', 'failed', 'skipped')),
  send_key text not null,
  attempts integer not null default 0,
  log_id uuid,
  error text,
  extra_charged boolean not null default false,
  extra_refunded boolean not null default false,
  claimed_at timestamptz,
  sent_at timestamptz,
  updated_at timestamptz not null default now(),
  unique (campaign_id, phone_key),
  unique (send_key)
);

create index if not exists wa_campaign_recipients_queue_idx
  on public.wa_campaign_recipients (campaign_id, status) where status in ('queued', 'sending');

alter table public.wa_campaigns enable row level security;
alter table public.wa_campaign_recipients enable row level security;
drop policy if exists wa_campaigns_select_own on public.wa_campaigns;
create policy wa_campaigns_select_own on public.wa_campaigns
  for select to authenticated using (tenant_user_id = (select auth.uid()));
drop policy if exists wa_campaign_recipients_select_own on public.wa_campaign_recipients;
create policy wa_campaign_recipients_select_own on public.wa_campaign_recipients
  for select to authenticated using (tenant_user_id = (select auth.uid()));
revoke all on public.wa_campaigns, public.wa_campaign_recipients from anon, authenticated;
grant select on public.wa_campaigns, public.wa_campaign_recipients to authenticated;

-- ── هل المحل يرسل من رقمه الخاص؟ ──────────────────────────────────────────────
create or replace function public.wa_campaign_own_number(p_tenant uuid)
returns boolean
language sql
stable
security definer
set search_path to 'public'
as $function$
  select exists (
    select 1 from public.tenant_whatsapp_gateways g
    where g.user_id = p_tenant
      and g.whatsapp_provider = 'cloud_api'
      and coalesce(trim(g.cloud_waba_id), '') <> ''
  );
$function$;
revoke all on function public.wa_campaign_own_number(uuid) from public, anon, authenticated;

/*
  زبائن المحل من بطاقاته التي وصلت (آخر 365 يوماً)، رقم واحد = زبون واحد (آخر اسم وسيارة).
  p_filters (jsonb، كلها اختيارية وتُجمع بـ «و»):
    {"absent_days": 60}                     آخر زيارة قبل أكثر من 60 يوماً
    {"cars": ["كورولا","نيسان سني"]}          اسم السيارة (بعد التطبيع) من هذه القائمة
    {"phones": ["07701234567", ...]}        اختيار يدوي
  {} = كل الزبائن. من أوقف لا يظهر أبداً.
*/
create or replace function public.wa_campaign_audience_rows(p_tenant uuid, p_filters jsonb)
returns table (
  phone text, phone_key text, customer_name text, car text, car_key text,
  last_visit timestamptz, visits integer
)
language sql
stable
security definer
set search_path to 'public'
as $function$
  with f as (
    select
      nullif(p_filters ->> 'absent_days', '')::int as absent_days,
      case when jsonb_typeof(p_filters -> 'cars') = 'array'
           then array(select public.wa_campaign_car_key(x)
                      from jsonb_array_elements_text(p_filters -> 'cars') x) end as cars,
      case when jsonb_typeof(p_filters -> 'phones') = 'array'
           then array(select public.wa_phone_key(x)
                      from jsonb_array_elements_text(p_filters -> 'phones') x) end as phones
  ),
  cards as (
    select l.to_phone, public.wa_phone_key(l.to_phone) as pk, l.created_at,
           nullif(trim(l.card_payload ->> 'customer'), '') as cname,
           nullif(trim(l.card_payload ->> 'car'), '') as cname_car
    from public.whatsapp_message_logs l
    where l.tenant_user_id = p_tenant
      and l.template_key = 'oil_change_card'
      and l.status in ('sent', 'delivered', 'read')
      and l.created_at > now() - interval '365 days'
      and length(public.wa_phone_key(l.to_phone)) >= 8
  ),
  people as (
    select distinct on (c.pk)
      c.to_phone, c.pk, c.cname, c.cname_car,
      max(c.created_at) over (partition by c.pk) as last_visit,
      count(*) over (partition by c.pk)::int as visits
    from cards c
    order by c.pk, c.created_at desc
  )
  select p.to_phone, p.pk, p.cname, p.cname_car, public.wa_campaign_car_key(p.cname_car),
         p.last_visit, p.visits
  from people p, f
  where not exists (
      select 1 from public.wa_recipient_consent rc
      where rc.tenant_user_id = p_tenant and rc.phone_key = p.pk and rc.status = 'opted_out')
    and (f.absent_days is null or p.last_visit < now() - make_interval(days => f.absent_days))
    and (f.cars is null or cardinality(f.cars) = 0 or public.wa_campaign_car_key(p.cname_car) = any (f.cars))
    and (f.phones is null or p.pk = any (f.phones))
$function$;
revoke all on function public.wa_campaign_audience_rows(uuid, jsonb) from public, anon, authenticated;

-- للتطبيق: العدد + عينة/قائمة (للاختيار اليدوي) + هل الإرسال متاح + الرصيد.
create or replace function public.wa_campaign_audience_preview(
  p_filters jsonb default '{}'::jsonb,
  p_limit integer default 50,
  p_offset integer default 0
)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'public'
as $function$
declare
  v_tenant uuid := auth.uid();
  v_count integer;
  v_rows jsonb;
  v_balance integer;
begin
  if v_tenant is null then raise exception 'not_authenticated'; end if;
  if not public.wa_campaign_own_number(v_tenant) then
    return jsonb_build_object('allowed', false, 'reason', 'shared_number');
  end if;

  select count(*) into v_count from public.wa_campaign_audience_rows(v_tenant, coalesce(p_filters, '{}'::jsonb));
  select coalesce(jsonb_agg(to_jsonb(r) order by r.last_visit desc), '[]'::jsonb) into v_rows
  from (
    select a.phone, a.customer_name, a.car, a.last_visit, a.visits
    from public.wa_campaign_audience_rows(v_tenant, coalesce(p_filters, '{}'::jsonb)) a
    order by a.last_visit desc
    limit least(greatest(coalesce(p_limit, 50), 0), 500)
    offset greatest(coalesce(p_offset, 0), 0)
  ) r;
  select balance into v_balance from public.wa_message_wallet where tenant_user_id = v_tenant;

  return jsonb_build_object(
    'allowed', true,
    'count', v_count,
    'rows', v_rows,
    'units_per_message', 2,
    'units_needed', v_count * 2,
    'balance', coalesce(v_balance, 0)
  );
end;
$function$;
revoke all on function public.wa_campaign_audience_preview(jsonb, integer, integer) from public, anon;
grant execute on function public.wa_campaign_audience_preview(jsonb, integer, integer) to authenticated;

-- أسماء السيارات (بعد التطبيع) وعدد زبائن كل منها، لاختيار «حسب السيارة».
create or replace function public.wa_campaign_car_list()
returns jsonb
language plpgsql
stable
security definer
set search_path to 'public'
as $function$
declare
  v_tenant uuid := auth.uid();
begin
  if v_tenant is null then raise exception 'not_authenticated'; end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('car', x.car, 'count', x.n) order by x.n desc, x.car)
    from (
      select min(a.car) as car, count(*)::int as n
      from public.wa_campaign_audience_rows(v_tenant, '{}'::jsonb) a
      where a.car_key is not null
      group by a.car_key
    ) x
  ), '[]'::jsonb);
end;
$function$;
revoke all on function public.wa_campaign_car_list() from public, anon;
grant execute on function public.wa_campaign_car_list() to authenticated;

/*
  حفظ قالب: p_ready_key لنسخ قالب جاهز (مرة واحدة لكل محل)، أو عنوان + نص لقالب المحل.
  تعديل قالب يعيده «مسودة» فترفعه البوابة من جديد (ج3). القالب المستعمل في حملة جارية لا يُعدّل.
*/
create or replace function public.wa_campaign_template_save(
  p_id uuid default null,
  p_title text default null,
  p_body text default null,
  p_ready_key text default null
)
returns uuid
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_tenant uuid := auth.uid();
  v_ready public.wa_campaign_ready_catalog%rowtype;
  v_id uuid;
  v_title text := nullif(trim(coalesce(p_title, '')), '');
  v_body text := nullif(trim(coalesce(p_body, '')), '');
begin
  if v_tenant is null then raise exception 'not_authenticated'; end if;
  if not public.wa_campaign_own_number(v_tenant) then raise exception 'shared_number'; end if;

  if p_ready_key is not null then
    select * into v_ready from public.wa_campaign_ready_catalog where ready_key = p_ready_key and active;
    if v_ready.ready_key is null then raise exception 'unknown_ready_template'; end if;
    select id into v_id from public.wa_campaign_templates
    where tenant_user_id = v_tenant and ready_key = p_ready_key and archived_at is null;
    if v_id is null then
      insert into public.wa_campaign_templates (tenant_user_id, ready_key, title_ar, body_ar)
      values (v_tenant, v_ready.ready_key, v_ready.title_ar, v_ready.body_ar)
      returning id into v_id;
    end if;
    return v_id;
  end if;

  if v_title is null or v_body is null then raise exception 'title_and_body_required'; end if;
  if v_body like '%{{%' or v_body like '%}}%' then raise exception 'use_token_buttons'; end if;

  if p_id is null then
    insert into public.wa_campaign_templates (tenant_user_id, title_ar, body_ar)
    values (v_tenant, v_title, v_body)
    returning id into v_id;
    return v_id;
  end if;

  if exists (select 1 from public.wa_campaigns
             where template_id = p_id and status in ('queued', 'sending', 'paused')) then
    raise exception 'template_in_use';
  end if;
  update public.wa_campaign_templates
  set title_ar = v_title,
      body_ar = v_body,
      status = case when body_ar = v_body then status else 'draft' end,
      reject_reason = case when body_ar = v_body then reject_reason else null end,
      updated_at = now()
  where id = p_id and tenant_user_id = v_tenant and archived_at is null and ready_key is null
  returning id into v_id;
  if v_id is null then raise exception 'template_not_found'; end if;
  return v_id;
end;
$function$;
revoke all on function public.wa_campaign_template_save(uuid, text, text, text) from public, anon;
grant execute on function public.wa_campaign_template_save(uuid, text, text, text) to authenticated;

create or replace function public.wa_campaign_template_archive(p_id uuid)
returns void
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_tenant uuid := auth.uid();
begin
  if v_tenant is null then raise exception 'not_authenticated'; end if;
  if exists (select 1 from public.wa_campaigns
             where template_id = p_id and status in ('queued', 'sending', 'paused')) then
    raise exception 'template_in_use';
  end if;
  update public.wa_campaign_templates set archived_at = now(), updated_at = now()
  where id = p_id and tenant_user_id = v_tenant and archived_at is null;
end;
$function$;
revoke all on function public.wa_campaign_template_archive(uuid) from public, anon;
grant execute on function public.wa_campaign_template_archive(uuid) to authenticated;

/*
  إنشاء حملة: قالب معتمد + معايير (أو أرقام يدوية) + params ({"offer": "..."} لمتغير {العرض}).
  حملة واحدة جارية لكل محل. الرصيد يجب أن يكفي وحدتين × العدد عند الإنشاء
  (الخصم الفعلي عند كل إرسال). الحد 3000 زبون للحملة.
*/
create or replace function public.wa_campaign_create(
  p_template_id uuid,
  p_filters jsonb default '{}'::jsonb,
  p_params jsonb default '{}'::jsonb,
  p_title text default null
)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_tenant uuid := auth.uid();
  v_tpl public.wa_campaign_templates%rowtype;
  v_count integer;
  v_balance integer;
  v_id uuid;
  v_offer text := nullif(trim(coalesce(p_params ->> 'offer', '')), '');
begin
  if v_tenant is null then raise exception 'not_authenticated'; end if;
  if not public.wa_campaign_own_number(v_tenant) then
    return jsonb_build_object('ok', false, 'error', 'shared_number');
  end if;

  select * into v_tpl from public.wa_campaign_templates
  where id = p_template_id and tenant_user_id = v_tenant and archived_at is null;
  if v_tpl.id is null then return jsonb_build_object('ok', false, 'error', 'template_not_found'); end if;
  if v_tpl.status <> 'approved' then
    return jsonb_build_object('ok', false, 'error', 'template_not_approved', 'status', v_tpl.status);
  end if;
  if v_tpl.body_ar like '%{العرض}%' and v_offer is null then
    return jsonb_build_object('ok', false, 'error', 'offer_required');
  end if;
  if v_offer is not null and (length(v_offer) > 300 or v_offer ~ '[\n\t]' or v_offer ~ ' {5,}') then
    -- قيود ميتا على قيمة المتغير: بلا أسطر جديدة ولا مسافات متتالية كثيرة.
    return jsonb_build_object('ok', false, 'error', 'offer_invalid');
  end if;

  if exists (select 1 from public.wa_campaigns
             where tenant_user_id = v_tenant and status in ('queued', 'sending', 'paused')) then
    return jsonb_build_object('ok', false, 'error', 'campaign_running');
  end if;

  select count(*) into v_count from public.wa_campaign_audience_rows(v_tenant, coalesce(p_filters, '{}'::jsonb));
  if v_count = 0 then return jsonb_build_object('ok', false, 'error', 'no_recipients'); end if;
  if v_count > 3000 then
    return jsonb_build_object('ok', false, 'error', 'too_many', 'count', v_count, 'max', 3000);
  end if;

  select balance into v_balance from public.wa_message_wallet where tenant_user_id = v_tenant;
  if coalesce(v_balance, 0) < v_count * 2 then
    return jsonb_build_object('ok', false, 'error', 'insufficient_balance',
      'count', v_count, 'units_needed', v_count * 2, 'balance', coalesce(v_balance, 0));
  end if;

  insert into public.wa_campaigns (tenant_user_id, template_id, title_ar, params, filters, total)
  values (v_tenant, v_tpl.id, coalesce(nullif(trim(p_title), ''), v_tpl.title_ar),
          jsonb_strip_nulls(jsonb_build_object('offer', v_offer)),
          coalesce(p_filters, '{}'::jsonb), v_count)
  returning id into v_id;

  insert into public.wa_campaign_recipients
    (campaign_id, tenant_user_id, phone, phone_key, customer_name, car, send_key)
  select v_id, v_tenant, a.phone, a.phone_key, a.customer_name, a.car,
         'wac:' || v_id || ':' || a.phone_key
  from public.wa_campaign_audience_rows(v_tenant, coalesce(p_filters, '{}'::jsonb)) a;

  return jsonb_build_object('ok', true, 'campaign_id', v_id, 'count', v_count,
                            'units_needed', v_count * 2);
end;
$function$;
revoke all on function public.wa_campaign_create(uuid, jsonb, jsonb, text) from public, anon;
grant execute on function public.wa_campaign_create(uuid, jsonb, jsonb, text) to authenticated;

-- إيقاف حملة: من لم يُرسل له بعد يُترك (skipped: cancelled). ما أُرسل لا يُسترجع.
create or replace function public.wa_campaign_cancel(p_campaign_id uuid)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_tenant uuid := auth.uid();
  v_n integer;
begin
  if v_tenant is null then raise exception 'not_authenticated'; end if;
  update public.wa_campaigns set status = 'cancelled', finished_at = now(), updated_at = now()
  where id = p_campaign_id and tenant_user_id = v_tenant and status in ('queued', 'sending', 'paused');
  if not found then return jsonb_build_object('ok', false, 'error', 'not_active'); end if;

  update public.wa_campaign_recipients
  set status = 'skipped', error = 'cancelled', updated_at = now()
  where campaign_id = p_campaign_id and status = 'queued';
  get diagnostics v_n = row_count;

  update public.wa_campaigns
  set skipped = skipped + v_n, updated_at = now()
  where id = p_campaign_id;
  return jsonb_build_object('ok', true, 'skipped', v_n);
end;
$function$;
revoke all on function public.wa_campaign_cancel(uuid) from public, anon;
grant execute on function public.wa_campaign_cancel(uuid) to authenticated;

-- استئناف حملة أُوقفت مؤقتاً (رصيد/دفع) بعد أن يحل المالك السبب.
create or replace function public.wa_campaign_resume(p_campaign_id uuid)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_tenant uuid := auth.uid();
begin
  if v_tenant is null then raise exception 'not_authenticated'; end if;
  update public.wa_campaigns set status = 'sending', pause_reason = null, updated_at = now()
  where id = p_campaign_id and tenant_user_id = v_tenant and status = 'paused';
  if not found then return jsonb_build_object('ok', false, 'error', 'not_paused'); end if;
  return jsonb_build_object('ok', true);
end;
$function$;
revoke all on function public.wa_campaign_resume(uuid) from public, anon;
grant execute on function public.wa_campaign_resume(uuid) to authenticated;

/*
  ── للمهمة الدورية فقط (service_role) ──
  تحجز دفعة للإرسال: من 10:00 إلى 21:00 بتوقيت بغداد فقط، p_per_campaign لكل حملة.
  تعيد فحص الإيقاف والرصيد (وحدتان) قبل كل رسالة؛ رصيد غير كافٍ → تتوقف الحملة مؤقتاً.
  صف عالق في «sending» أكثر من 15 دقيقة يعود للطابور (البوابة تمنع التكرار بمفتاح الإرسال).
*/
create or replace function public.wa_campaign_claim_batch(
  p_per_campaign integer default 20,
  p_now timestamptz default now()
)
returns table (
  recipient_id uuid, campaign_id uuid, tenant_user_id uuid, phone text, customer_name text,
  car text, send_key text, template_meta_name text, template_body_ar text, params jsonb
)
language plpgsql
security definer
set search_path to 'public'
as $function$
#variable_conflict use_column
declare
  v_hour integer := extract(hour from (p_now at time zone 'Asia/Baghdad'));
  v_c record;
  v_balance integer;
  v_room integer;
begin
  update public.wa_campaign_recipients r
  set status = 'queued', updated_at = now()
  where r.status = 'sending' and r.claimed_at < p_now - interval '15 minutes';

  if v_hour < 10 or v_hour >= 21 then
    return;
  end if;

  for v_c in
    select c.id, c.tenant_user_id, c.params, t.meta_name, t.body_ar, t.status as tpl_status
    from public.wa_campaigns c
    join public.wa_campaign_templates t on t.id = c.template_id
    where c.status in ('queued', 'sending')
    order by c.created_at
    for update of c skip locked
  loop
    if v_c.tpl_status <> 'approved' or v_c.meta_name is null then
      update public.wa_campaigns set status = 'paused', pause_reason = 'template_not_approved',
        updated_at = now() where id = v_c.id;
      continue;
    end if;
    if not public.wa_campaign_own_number(v_c.tenant_user_id) then
      update public.wa_campaigns set status = 'paused', pause_reason = 'shared_number',
        updated_at = now() where id = v_c.id;
      continue;
    end if;

    -- من أوقف بعد إنشاء الحملة
    with stopped as (
      update public.wa_campaign_recipients r
      set status = 'skipped', error = 'opted_out', updated_at = now()
      where r.campaign_id = v_c.id and r.status = 'queued'
        and exists (select 1 from public.wa_recipient_consent rc
                    where rc.tenant_user_id = v_c.tenant_user_id
                      and rc.phone_key = r.phone_key and rc.status = 'opted_out')
      returning 1
    )
    update public.wa_campaigns set skipped = skipped + (select count(*) from stopped)
    where id = v_c.id;

    select w.balance into v_balance from public.wa_message_wallet w
    where w.tenant_user_id = v_c.tenant_user_id;
    v_room := least(greatest(coalesce(p_per_campaign, 20), 1), coalesce(v_balance, 0) / 2);
    if v_room < 1 then
      if exists (select 1 from public.wa_campaign_recipients r
                 where r.campaign_id = v_c.id and r.status = 'queued') then
        update public.wa_campaigns set status = 'paused', pause_reason = 'insufficient_balance',
          updated_at = now() where id = v_c.id;
      end if;
      continue;
    end if;

    update public.wa_campaigns
    set status = 'sending', started_at = coalesce(started_at, p_now), updated_at = now()
    where id = v_c.id and status = 'queued';

    return query
    with picked as (
      select r.id from public.wa_campaign_recipients r
      where r.campaign_id = v_c.id and r.status = 'queued'
      order by r.id
      limit v_room
      for update skip locked
    )
    update public.wa_campaign_recipients r
    set status = 'sending', attempts = r.attempts + 1, claimed_at = p_now, updated_at = now()
    from picked
    where r.id = picked.id
    returning r.id, r.campaign_id, r.tenant_user_id, r.phone, r.customer_name, r.car,
              r.send_key, v_c.meta_name, v_c.body_ar, v_c.params;

    perform public.wa_campaign_refresh(v_c.id);
  end loop;
end;
$function$;
revoke all on function public.wa_campaign_claim_batch(integer, timestamptz) from public, anon, authenticated;
grant execute on function public.wa_campaign_claim_batch(integer, timestamptz) to service_role;

-- يعيد حساب العدادات من الصفوف، ويُنهي الحملة إن لم يبق شيء.
create or replace function public.wa_campaign_refresh(p_campaign_id uuid)
returns void
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_open integer;
begin
  update public.wa_campaigns c
  set sent = s.sent, failed = s.failed, skipped = s.skipped, updated_at = now()
  from (
    select count(*) filter (where status = 'sent')::int as sent,
           count(*) filter (where status = 'failed')::int as failed,
           count(*) filter (where status = 'skipped')::int as skipped,
           count(*) filter (where status in ('queued', 'sending'))::int as open
    from public.wa_campaign_recipients where campaign_id = p_campaign_id
  ) s
  where c.id = p_campaign_id
  returning s.open into v_open;

  if v_open = 0 then
    update public.wa_campaigns set status = 'done', finished_at = coalesce(finished_at, now()),
      updated_at = now()
    where id = p_campaign_id and status in ('queued', 'sending', 'paused');
  end if;
end;
$function$;
revoke all on function public.wa_campaign_refresh(uuid) from public, anon, authenticated;
grant execute on function public.wa_campaign_refresh(uuid) to service_role;

/*
  نتيجة إرسال رسالة (من المهمة الدورية بعد رد البوابة):
    p_status 'sent' (قبلتها ميتا) | 'failed' | 'retry' (يعود للطابور، بحد 3 محاولات).
    p_error رمز ميتا أو البوابة: 131042 (مشكلة دفع المحل) يوقف الحملة مؤقتاً.
*/
create or replace function public.wa_campaign_mark(
  p_recipient_id uuid,
  p_status text,
  p_log_id uuid default null,
  p_error text default null
)
returns void
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_r public.wa_campaign_recipients%rowtype;
begin
  if p_status not in ('sent', 'failed', 'retry') then raise exception 'bad_status'; end if;
  select * into v_r from public.wa_campaign_recipients where id = p_recipient_id for update;
  if v_r.id is null or v_r.status not in ('sending', 'queued') then return; end if;

  if p_status = 'retry' and v_r.attempts < 3 then
    update public.wa_campaign_recipients
    set status = 'queued', error = p_error, updated_at = now() where id = v_r.id;
  else
    update public.wa_campaign_recipients
    set status = case when p_status = 'sent' then 'sent' else 'failed' end,
        log_id = coalesce(p_log_id, log_id),
        error = case when p_status = 'sent' then null else coalesce(p_error, 'failed') end,
        sent_at = case when p_status = 'sent' then now() else sent_at end,
        updated_at = now()
    where id = v_r.id;
  end if;

  if coalesce(p_error, '') ~ '131042|insufficient_balance|send_blocked' then
    update public.wa_campaigns
    set status = 'paused',
        pause_reason = case when p_error ~ '131042' then 'payment_issue'
                            when p_error ~ 'send_blocked' then 'send_blocked'
                            else 'insufficient_balance' end,
        updated_at = now()
    where id = v_r.campaign_id and status in ('queued', 'sending');
  end if;

  perform public.wa_campaign_refresh(v_r.campaign_id);
end;
$function$;
revoke all on function public.wa_campaign_mark(uuid, text, uuid, text) from public, anon, authenticated;
grant execute on function public.wa_campaign_mark(uuid, text, uuid, text) to service_role;

-- الوحدة الثانية بعد قبول ميتا. مفتاحها «<send_key>#mk» عائلة مستقلة عن التسوية العامة.
create or replace function public.wa_campaign_charge_extra(p_recipient_id uuid)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_r public.wa_campaign_recipients%rowtype;
  v_res jsonb;
begin
  select * into v_r from public.wa_campaign_recipients where id = p_recipient_id for update;
  if v_r.id is null or v_r.status <> 'sent' then
    return jsonb_build_object('ok', false, 'error', 'not_sent');
  end if;
  if v_r.extra_charged then return jsonb_build_object('ok', true, 'duplicate', true); end if;

  v_res := public.wa_wallet_debit_one(v_r.tenant_user_id, v_r.send_key || '#mk', null, 'marketing_extra', v_r.log_id);
  if coalesce((v_res ->> 'ok')::boolean, false) then
    update public.wa_campaign_recipients set extra_charged = true, updated_at = now() where id = v_r.id;
  else
    -- لا رصيد للوحدة الثانية: نوقف الحملة ولا نرسل المزيد.
    update public.wa_campaigns set status = 'paused', pause_reason = 'insufficient_balance', updated_at = now()
    where id = v_r.campaign_id and status in ('queued', 'sending');
  end if;
  return v_res;
end;
$function$;
revoke all on function public.wa_campaign_charge_extra(uuid) from public, anon, authenticated;
grant execute on function public.wa_campaign_charge_extra(uuid) to service_role;

/*
  تسوية الوحدة الثانية: رسالة قبلتها ميتا ثم فشلت (سجلها failed/rejected) → تُعاد وحدتها الثانية
  (الأولى تعيدها wa_wallet_settle_failed كالعادة). تُشغّل مرتين بلا أثر مزدوج.
*/
create or replace function public.wa_campaign_settle_extra()
returns integer
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_row record;
  v_n integer := 0;
  v_lot uuid;
begin
  for v_row in
    select r.id, r.tenant_user_id, r.send_key, r.campaign_id, l.status as log_status
    from public.wa_campaign_recipients r
    join public.whatsapp_message_logs l on l.id = r.log_id
    where r.extra_charged and not r.extra_refunded
      and l.status in ('failed', 'rejected')
    for update of r skip locked
  loop
    select lot_id into v_lot from public.wa_message_ledger
    where tenant_user_id = v_row.tenant_user_id and idempotency_key = v_row.send_key || '#mk';

    begin
      insert into public.wa_message_ledger
        (tenant_user_id, lot_id, delta, reason, send_kind, idempotency_key, meta)
      values (v_row.tenant_user_id, v_lot, 1, 'refund_failed_send', 'marketing_extra',
              v_row.send_key || '#mk#r1', jsonb_build_object('campaign_id', v_row.campaign_id));
      if v_lot is not null then
        update public.wa_message_lots
        set messages_remaining = messages_remaining + 1,
            status = case when status = 'exhausted' and expires_at > now() then 'active' else status end
        where id = v_lot;
      end if;
      update public.wa_message_wallet set balance = balance + 1, updated_at = now()
      where tenant_user_id = v_row.tenant_user_id;
    exception when unique_violation then
      null;
    end;

    update public.wa_campaign_recipients
    set extra_refunded = true, status = 'failed', error = coalesce(error, 'meta_failed'), updated_at = now()
    where id = v_row.id;
    perform public.wa_campaign_refresh(v_row.campaign_id);
    v_n := v_n + 1;
  end loop;
  return v_n;
end;
$function$;
revoke all on function public.wa_campaign_settle_extra() from public, anon, authenticated;
grant execute on function public.wa_campaign_settle_extra() to service_role;
