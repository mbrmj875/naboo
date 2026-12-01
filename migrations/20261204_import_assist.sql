-- خطة الاستيراد، المرحلة 2: عدّاد استدعاءات import-assist (30 يومياً لكل حساب).
--
-- الحساب = المحل (كل أجهزة المحل على حساب المالك نفسه). اليوم بتوقيت بغداد.
-- لا يُحفظ شيء من الملف هنا: رقم فقط.
-- الرجوع: 20261204_import_assist.rollback.sql

begin;

create table if not exists public.import_assist_usage (
  user_id uuid not null references auth.users (id) on delete cascade,
  day     date not null,
  calls   integer not null default 0,
  primary key (user_id, day)
);

alter table public.import_assist_usage enable row level security;
revoke all on table public.import_assist_usage from public, anon, authenticated;

-- يحجز استدعاءً واحداً ذرّياً. يُرجع {allowed, used, cap}.
create or replace function public.import_assist_take()
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $function$
declare
  c_cap constant int := 30;
  v_uid uuid := auth.uid();
  v_day date := (now() at time zone 'Asia/Baghdad')::date;
  v_calls int;
begin
  if v_uid is null then
    raise exception 'AUTH_REQUIRED';
  end if;
  insert into public.import_assist_usage as u (user_id, day, calls)
  values (v_uid, v_day, 1)
  on conflict (user_id, day) do update
    set calls = u.calls + 1
    where u.calls < c_cap
  returning calls into v_calls;
  if v_calls is null then
    return jsonb_build_object('allowed', false, 'used', c_cap, 'cap', c_cap);
  end if;
  return jsonb_build_object('allowed', true, 'used', v_calls, 'cap', c_cap);
end;
$function$;

revoke all on function public.import_assist_take() from public, anon;
grant execute on function public.import_assist_take() to authenticated;

-- أيام قديمة لا قيمة لها.
delete from public.import_assist_usage where day < current_date - 30;

commit;
