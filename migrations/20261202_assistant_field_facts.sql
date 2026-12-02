-- ق2 (docs/specs/assistant_field_learning_plan_ar.md): المساعد يتعلّم من بطاقات الزيت الحقيقية.
-- مصدر مستمر: كل بطاقة تُرسَل بالواتساب (whatsapp_oil_card_pdf_jobs) فيها اسم السيارة كاملاً.
-- (بطاقة المزامنة service_orders لا تحمل اسم السيارة، فقط سنتها.)
-- قرار صاحب المشروع: السيارة والزيت فقط. لا لوحة ولا زبون ولا هاتف ولا اسم محل أو عامل.

create table if not exists public.assistant_field_facts (
  id          bigserial primary key,
  src_key     text not null unique,                 -- بصمة البطاقة (لا يُعرف منها الطلب)
  shop_key    text not null,                        -- بصمة المحل: لعدّ المحلات المختلفة فقط
  car_raw     text not null check (length(car_raw) between 1 and 60),
  year        smallint check (year between 1970 and 2100),
  engine      text check (length(engine) <= 10),    -- «2.4»
  viscosity   text check (length(viscosity) <= 12), -- «5W-30»
  liters      numeric(4, 2) check (liters between 0.5 and 15),
  odo_band    integer check (odo_band >= 0),        -- العداد مقرّباً لأسفل لكل 10 آلاف كم
  oil_brand   text check (length(oil_brand) <= 40),
  filter_raw  text check (length(filter_raw) <= 60),
  gear_oil    text check (length(gear_oil) <= 80),
  power_oil   text check (length(power_oil) <= 80),
  seen_week   date not null,
  make        text,                                  -- يملؤه التعلّم الليلي
  model       text,
  learned_at  timestamptz,
  created_at  timestamptz not null default now()
);
create index if not exists assistant_field_facts_todo on public.assistant_field_facts (learned_at) where learned_at is null;
create index if not exists assistant_field_facts_car on public.assistant_field_facts (make, model, engine);

alter table public.assistant_field_facts enable row level security;
revoke all on table public.assistant_field_facts from anon, authenticated;
revoke all on sequence public.assistant_field_facts_id_seq from anon, authenticated;

-- أرقام عربية («٢٧٠٠») → لاتينية.
create or replace function public.assistant_latin_digits(t text) returns text
language sql immutable set search_path = '' as $$
  select translate(t, '٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹٫', '01234567890123456789.');
$$;

-- «1.500» / «1500» / «2» → «1.5» / «2.0». سنة مكتوبة بالخطأ («2010») أو رقم غريب → null.
create or replace function public.assistant_norm_engine(e text) returns text
language sql immutable set search_path = '' as $$
  select case
    when x is null then null
    when x ~ '^[0-9]{4}$' and x::int between 1990 and 2030 and x::int % 100 <> 0 then null
    when x ~ '^[0-9]{3,4}$' and x::int between 800 and 8000 then to_char(round(x::int / 1000.0, 1), 'FM9.0')
    when x ~ '^[0-9]+(\.[0-9]+)?$' and x::numeric between 0.8 and 8 then to_char(round(x::numeric, 1), 'FM9.0')
    else null end
  from (select nullif(btrim(public.assistant_latin_digits(e)), '') as x) s;
$$;

-- «5W30» / «5w-30» → «5W-30».
create or replace function public.assistant_norm_visc(v text) returns text
language sql immutable set search_path = '' as $$
  select case when m is null then null else m[1] || 'W-' || m[2] end
  from (select regexp_match(upper(public.assistant_latin_digits(coalesce(v, ''))), '(\d{1,2})\s*W\s*-?\s*(\d{1,2})') as m) s;
$$;

create or replace function public.assistant_field_fact_from_card(p_tenant uuid, p_ref text, p jsonb, p_at timestamptz)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_car text := left(btrim(coalesce(p->>'car', '')), 60);
  v_odo text := regexp_replace(public.assistant_latin_digits(coalesce(p->>'odo_current', '')), '[^0-9]', '', 'g');
  v_year text := btrim(public.assistant_latin_digits(coalesce(p->>'car_model', '')));
  v_filter text := substring(coalesce(p->>'filters', '') from 'فلتر المحرك:\s*([^—،]+)');
  v_lit numeric := nullif(substring(public.assistant_latin_digits(coalesce(p->>'oil_size', '')) from '^\s*([0-9]+(?:\.[0-9]+)?)'), '')::numeric;
begin
  if v_car = '' or v_car = '-' then return; end if;
  insert into public.assistant_field_facts
    (src_key, shop_key, car_raw, year, engine, viscosity, liters, odo_band, oil_brand, filter_raw, gear_oil, power_oil, seen_week)
  values (
    md5('card:' || p_tenant::text || ':' || coalesce(p_ref, '')),
    left(md5('shop:' || p_tenant::text || ':naboo-field-v1'), 12),
    v_car,
    case when v_year ~ '^[0-9]{4}$' and v_year::int between 1970 and 2100 then v_year::smallint end,
    public.assistant_norm_engine(p->>'engine'),
    public.assistant_norm_visc(p->>'oil_grade'),
    case when v_lit between 0.5 and 15 then v_lit end,
    case when length(v_odo) between 1 and 7 then (v_odo::int / 10000) * 10000 end,
    nullif(nullif(left(btrim(coalesce(p->>'oil_brand', '')), 40), ''), '-'),
    nullif(left(btrim(coalesce(v_filter, '')), 60), ''),
    nullif(nullif(left(btrim(coalesce(p->>'hyd_gear', '')), 80), ''), '-'),
    nullif(nullif(left(btrim(coalesce(p->>'hyd_power', '')), 80), ''), '-'),
    date_trunc('week', p_at)::date
  )
  on conflict (src_key) do nothing;
end $$;
revoke all on function public.assistant_field_fact_from_card(uuid, text, jsonb, timestamptz) from public, anon, authenticated;

create or replace function public.assistant_field_fact_trg() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  -- لا تُفشل إرسال البطاقة أبداً بسبب التعلّم.
  begin
    perform public.assistant_field_fact_from_card(new.tenant_user_id, new.order_ref, new.card_payload, new.created_at);
  exception when others then null;
  end;
  return new;
end $$;
revoke all on function public.assistant_field_fact_trg() from public, anon, authenticated;

drop trigger if exists assistant_field_fact on public.whatsapp_oil_card_pdf_jobs;
create trigger assistant_field_fact after insert on public.whatsapp_oil_card_pdf_jobs
  for each row execute function public.assistant_field_fact_trg();

-- الماضي مرة واحدة.
select public.assistant_field_fact_from_card(tenant_user_id, order_ref, card_payload, created_at)
  from public.whatsapp_oil_card_pdf_jobs;
