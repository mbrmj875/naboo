/*
  سجل السيارة على naboo.fun/c/{token} (خطة سجل السيارة، المرحلة 0:
  docs/specs/car_qr_record_plan_ar.md).

  - لكل سيارة نسخة واحدة من سجلها، ولها رمز أو أكثر يُطبع على ملصقها.
  - رموز متعددة للسيارة نفسها: جهازان بلا إنترنت قد يطبعان رمزين مختلفين،
    فيبقى الاثنان يعملان. أي طباعة بعدها تأخذ أقدم رمز ساري.
  - الجدولان مغلقان (RLS بلا سياسات): لا يُقرآن ولا يُكتبان مباشرة من أي عميل.
  - الكتابة بدالة للحساب المسجّل فقط، وباسم auth.uid() دائماً. كل أجهزة المحل
    تدخل بحساب المالك نفسه (الموظفون برمز PIN على الجهاز).
  - القراءة العامة بدالة تأخذ الرمز وحده، وتُرجع النسخة فقط.
  - معرّف السيارة (vehicle_gid) يحمل رقم اللوحة، فلا يُكتب في الرابط ولا
    تُرجعه القراءة العامة أبداً.
  - النسخة لا تحمل اسم الزبون ولا رقمه ولا أسعاراً: الجهاز يبنيها كذلك، والخادم
    يرفض أي مفتاح علوي غير المسموح به.
*/

create table if not exists public.public_cars (
  owner_uid       uuid not null,
  vehicle_gid     text not null
                  check (char_length(vehicle_gid) between 1 and 96),
  local_tenant_id integer not null default 1,
  -- السيارة وآخر زياراتها والغيار القادم وبيانات المحل.
  snapshot        jsonb not null
                  check (jsonb_typeof(snapshot) = 'object'
                         and pg_column_size(snapshot) <= 32768),
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now(),
  primary key (owner_uid, vehicle_gid)
);

create table if not exists public.public_car_tokens (
  token       text primary key
              check (token ~ '^[A-Za-z0-9]{22,64}$'),
  owner_uid   uuid not null,
  vehicle_gid text not null check (char_length(vehicle_gid) between 1 and 96),
  created_at  timestamptz not null default now(),
  -- «رمز جديد» (بيع السيارة مثلاً): الرموز القديمة لا تُظهر السجل للعامة.
  revoked_at  timestamptz
);

create index if not exists public_car_tokens_vehicle_idx
  on public.public_car_tokens (owner_uid, vehicle_gid, created_at);
create index if not exists public_car_tokens_owner_day_idx
  on public.public_car_tokens (owner_uid, created_at);

alter table public.public_cars enable row level security;
alter table public.public_car_tokens enable row level security;
revoke all on table public.public_cars from public, anon, authenticated;
revoke all on table public.public_car_tokens from public, anon, authenticated;

-- ------------------------------------------------------------------ الرمز الساري
-- أقدم رمز غير مُبطل للسيارة. داخلية: لا تُمنح لأحد.
create or replace function public._car_active_token(p_uid uuid, p_vehicle_gid text)
returns text
language sql
stable
security definer
set search_path = public
as $$
  select t.token
    from public.public_car_tokens t
   where t.owner_uid = p_uid
     and t.vehicle_gid = p_vehicle_gid
     and t.revoked_at is null
   order by t.created_at, t.token
   limit 1;
$$;

-- ------------------------------------------------------------------ الرفع
-- يسجّل الرمز إن كان جديداً، ويحدّث نسخة السيارة، ويُرجع الرمز الساري الذي
-- تطبعه الأجهزة من الآن (قد يكون غير رمز هذا الجهاز، أو null بعد الإبطال).
create or replace function public.car_publish(
  p_token text,
  p_local_tenant_id integer,
  p_vehicle_gid text,
  p_snapshot jsonb
)
returns text
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid uuid := auth.uid();
  v_today int;
  v_owner uuid;
  v_gid text;
  v_bad text;
begin
  if v_uid is null then
    raise exception 'CAR_UNAUTHENTICATED' using errcode = 'P0001';
  end if;
  if p_token is null or p_token !~ '^[A-Za-z0-9]{22,64}$' then
    raise exception 'CAR_BAD_TOKEN' using errcode = 'P0001';
  end if;
  if p_vehicle_gid is null or char_length(p_vehicle_gid) not between 1 and 96 then
    raise exception 'CAR_BAD_VEHICLE' using errcode = 'P0001';
  end if;
  if p_snapshot is null or jsonb_typeof(p_snapshot) <> 'object' then
    raise exception 'CAR_BAD_SNAPSHOT' using errcode = 'P0001';
  end if;
  -- مفاتيح النسخة المسموحة فقط: لا مكان لبيانات الزبون.
  select k into v_bad
    from jsonb_object_keys(p_snapshot) k
   where k not in ('v', 'car', 'plate', 'next', 'visits', 'store', 'colors')
   limit 1;
  if v_bad is not null then
    raise exception 'CAR_SNAPSHOT_KEY %', v_bad using errcode = 'P0001';
  end if;

  select t.owner_uid, t.vehicle_gid into v_owner, v_gid
    from public.public_car_tokens t
   where t.token = p_token;
  if not found then
    -- حدّ يومي للرموز الجديدة يمنع إغراق الجدول من حساب واحد.
    select count(*) into v_today from public.public_car_tokens
     where owner_uid = v_uid and created_at > now() - interval '1 day';
    if v_today >= 3000 then
      raise exception 'CAR_DAILY_LIMIT' using errcode = 'P0001';
    end if;
    insert into public.public_car_tokens (token, owner_uid, vehicle_gid)
    values (p_token, v_uid, p_vehicle_gid)
    on conflict (token) do nothing;
    select t.owner_uid, t.vehicle_gid into v_owner, v_gid
      from public.public_car_tokens t
     where t.token = p_token;
  end if;
  -- رمز لحساب آخر أو لسيارة أخرى = رفض (لا يُستولى عليه ولا يُنقل).
  if v_owner is distinct from v_uid or v_gid is distinct from p_vehicle_gid then
    raise exception 'CAR_TOKEN_TAKEN' using errcode = 'P0001';
  end if;

  insert into public.public_cars
    (owner_uid, vehicle_gid, local_tenant_id, snapshot)
  values
    (v_uid, p_vehicle_gid, coalesce(p_local_tenant_id, 1), p_snapshot)
  on conflict (owner_uid, vehicle_gid) do update
    set snapshot = excluded.snapshot,
        local_tenant_id = excluded.local_tenant_id,
        updated_at = now();

  return public._car_active_token(v_uid, p_vehicle_gid);
end;
$$;

-- ------------------------------------------------------------------ القراءة العامة
-- الرمز وحده يكفي ولا يكشف غير النسخة. رمز بصيغة خاطئة لا يلمس الجداول.
create or replace function public.car_public_get(p_token text)
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v jsonb;
  v_revoked timestamptz;
begin
  if p_token is null or p_token !~ '^[A-Za-z0-9]{22,64}$' then
    return null;
  end if;
  select c.snapshot, t.revoked_at
    into v, v_revoked
    from public.public_car_tokens t
    join public.public_cars c
      on c.owner_uid = t.owner_uid and c.vehicle_gid = t.vehicle_gid
   where t.token = p_token;
  if not found then
    return null;
  end if;
  if v_revoked is not null then
    return jsonb_build_object('state', 'revoked');
  end if;
  return v;
end;
$$;

-- ------------------------------------------------------------------ مسح داخل التطبيق
-- جهاز في المحل مسح ملصقاً لم يُطبع عنده: يعرف السيارة من الرمز، لحسابه فقط.
-- الرمز المُبطل يبقى يفتح السيارة داخل المحل.
create or replace function public.car_owner_lookup(p_token text)
returns text
language sql
stable
security definer
set search_path = public
as $$
  select t.vehicle_gid
    from public.public_car_tokens t
   where t.token = p_token and t.owner_uid = auth.uid();
$$;

-- هل للسيارة ملصق ساري؟ يُرجع رمزه، أو null.
create or replace function public.car_token_for_vehicle(p_vehicle_gid text)
returns text
language sql
stable
security definer
set search_path = public
as $$
  select public._car_active_token(auth.uid(), p_vehicle_gid);
$$;

-- ------------------------------------------------------------------ رمز جديد
-- يُبطل كل رموز السيارة (بيعت أو ضاع ملصقها)؛ الطباعة التالية تصنع رمزاً جديداً.
create or replace function public.car_revoke(p_vehicle_gid text)
returns integer
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid uuid := auth.uid();
  n integer;
begin
  if v_uid is null then
    raise exception 'CAR_UNAUTHENTICATED' using errcode = 'P0001';
  end if;
  update public.public_car_tokens
     set revoked_at = now()
   where owner_uid = v_uid
     and vehicle_gid = p_vehicle_gid
     and revoked_at is null;
  get diagnostics n = row_count;
  return n;
end;
$$;

revoke all on function public._car_active_token(uuid, text) from public, anon, authenticated;
revoke all on function public.car_publish(text, integer, text, jsonb) from public, anon;
revoke all on function public.car_public_get(text) from public;
revoke all on function public.car_owner_lookup(text) from public, anon;
revoke all on function public.car_token_for_vehicle(text) from public, anon;
revoke all on function public.car_revoke(text) from public, anon;
grant execute on function public.car_publish(text, integer, text, jsonb) to authenticated;
grant execute on function public.car_public_get(text) to anon, authenticated;
grant execute on function public.car_owner_lookup(text) to authenticated;
grant execute on function public.car_token_for_vehicle(text) to authenticated;
grant execute on function public.car_revoke(text) to authenticated;
