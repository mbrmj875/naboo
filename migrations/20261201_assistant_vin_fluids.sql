-- المساعد: كل سوائل السيارة + فكّ رقم الشاصي (docs/specs/assistant_vin_fluids_plan_ar.md).
-- الجدولان للخادم وحده (service role)، بلا صلاحيات للمستخدمين.

alter table public.assistant_car_specs
  add column if not exists fluids jsonb;

comment on column public.assistant_car_specs.fluids is
  'سوائل غير زيت المحرك: atf, manual_gear, brake, coolant, power_steering, differential. كل واحد {type, capacity_l?, color?}.';

create table if not exists public.assistant_vin_cache (
  vin text primary key check (vin ~ '^[A-HJ-NPR-Z0-9]{17}$'),
  decoded jsonb not null,
  source text not null default 'nhtsa',
  created_at timestamptz not null default now()
);

alter table public.assistant_vin_cache enable row level security;
