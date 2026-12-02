-- ق3 + ق4 (docs/specs/assistant_field_learning_plan_ar.md).

-- ق3: ما تضعه المحلات فعلاً لسيارة، محسوباً عند السؤال من assistant_field_facts (صغير ومفهرس).
-- شريحة العداد: أقل من 100 ألف / 100–200 ألف / فوق 200 ألف.
create or replace function public.assistant_field_stats(p_make text, p_model text, p_engine text, p_odo int)
returns jsonb language sql stable security definer set search_path = '' as $$
  with f as (
    select * from public.assistant_field_facts
     where make = p_make and model = p_model and (p_engine is null or engine = p_engine)
  ),
  band as (
    select case when p_odo is null then null when p_odo < 100000 then 0 when p_odo < 200000 then 100000 else 200000 end as lo
  ),
  fb as (
    select f.* from f, band
     where band.lo is not null and f.odo_band >= band.lo and (band.lo = 200000 or f.odo_band < band.lo + 100000)
  )
  select jsonb_build_object(
    'cards', (select count(*) from f),
    'shops', (select count(distinct shop_key) from f),
    'viscosity', (select coalesce(jsonb_agg(x order by x.n desc), '[]') from (
        select viscosity v, count(*) n, count(distinct shop_key) shops from f where viscosity is not null
         group by 1 order by 2 desc limit 3) x),
    'liters_median', (select percentile_cont(0.5) within group (order by liters) from f where liters is not null),
    'odo', case when (select lo from band) is null then null else jsonb_build_object(
        'from_km', (select lo from band),
        'cards', (select count(*) from fb),
        'shops', (select count(distinct shop_key) from fb),
        'viscosity', (select coalesce(jsonb_agg(x order by x.n desc), '[]') from (
            select viscosity v, count(*) n, count(distinct shop_key) shops from fb where viscosity is not null
             group by 1 order by 2 desc limit 3) x)) end
  );
$$;
revoke all on function public.assistant_field_stats(text, text, text, int) from public, anon, authenticated;

-- ق4: ملف السيارة العراقية لكل محل (الوارد، بدل مكينة، بدل كير). بالمساعد فقط.
-- المفتاح رقم الشاصي أو رقم اللوحة كما كتبه المحل؛ لا يخرج من حساب المحل ولا يدخل التعلّم.
create table if not exists public.assistant_vehicle_profile (
  tenant_id      text not null,
  vehicle_key    text not null check (length(vehicle_key) between 3 and 30),
  origin         text check (origin in ('gulf', 'us', 'korea', 'iraq_agency', 'europe', 'china', 'other')),
  swapped_engine text check (length(swapped_engine) <= 40),
  swapped_gear   text check (length(swapped_gear) <= 60),
  note           text check (length(note) <= 200),
  updated_at     timestamptz not null default now(),
  primary key (tenant_id, vehicle_key)
);
alter table public.assistant_vehicle_profile enable row level security;
revoke all on table public.assistant_vehicle_profile from anon, authenticated;
