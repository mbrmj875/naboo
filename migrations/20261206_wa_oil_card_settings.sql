-- شكل بطاقة غيار الزيت على واتساب — المرحلة 1 من docs/specs/oil_card_whatsapp_shape_plan_ar.md
-- 1) إعدادات الشكل لكل محل (صورة أو نص، أسطر مخفية، طلب التقييم).
-- 2) تواريخ القوالب (أُرسل للمراجعة / انقبل / انرفض) تُكتب بمشغّل واحد،
--    فتغطي كل من يكتب حالة القالب (البوابة، قالب التذكير، ويب هوك ميتا) بلا تعديل كودهم.

-- ——— 1. إعدادات شكل البطاقة ———
create table if not exists public.wa_oil_card_settings (
  tenant_user_id uuid primary key references auth.users (id) on delete cascade,
  mode text not null default 'image' check (mode in ('image', 'text')),
  hidden_fields text[] not null default '{}'::text[]
    check (hidden_fields <@ array[
      'car', 'odometer', 'oil', 'hyd_gear', 'hyd_power', 'filters',
      'products', 'services', 'discount', 'payment', 'employee', 'notes'
    ]::text[]),
  rating_ask boolean not null default true,
  updated_at timestamptz not null default now()
);

alter table public.wa_oil_card_settings enable row level security;

drop policy if exists wa_oil_card_settings_select_own on public.wa_oil_card_settings;
create policy wa_oil_card_settings_select_own on public.wa_oil_card_settings
  for select to authenticated using (tenant_user_id = (select auth.uid()));

drop policy if exists wa_oil_card_settings_insert_own on public.wa_oil_card_settings;
create policy wa_oil_card_settings_insert_own on public.wa_oil_card_settings
  for insert to authenticated with check (tenant_user_id = (select auth.uid()));

drop policy if exists wa_oil_card_settings_update_own on public.wa_oil_card_settings;
create policy wa_oil_card_settings_update_own on public.wa_oil_card_settings
  for update to authenticated
  using (tenant_user_id = (select auth.uid()))
  with check (tenant_user_id = (select auth.uid()));

revoke all on public.wa_oil_card_settings from anon;
revoke delete, truncate, references, trigger on public.wa_oil_card_settings from authenticated;
grant select, insert, update on public.wa_oil_card_settings to authenticated;

-- ——— 2. تواريخ القوالب ———
alter table public.tenant_whatsapp_templates
  add column if not exists submitted_at timestamptz,
  add column if not exists approved_at timestamptz,
  add column if not exists rejected_at timestamptz,
  add column if not exists body_text text;

create or replace function public.tenant_wa_templates_stamp_dates()
returns trigger
language plpgsql
set search_path = public
as $$
begin
  if tg_op = 'UPDATE' and new.status is not distinct from old.status then
    return new;
  end if;
  if new.status = 'pending' then
    new.submitted_at := now();
  elsif new.status = 'approved' then
    new.approved_at := now();
  elsif new.status = 'rejected' then
    new.rejected_at := now();
  end if;
  return new;
end;
$$;

drop trigger if exists tenant_wa_templates_stamp_dates on public.tenant_whatsapp_templates;
create trigger tenant_wa_templates_stamp_dates
  before insert or update of status on public.tenant_whatsapp_templates
  for each row execute function public.tenant_wa_templates_stamp_dates();

-- القوالب القائمة: لا نعرف متى قُبلت. نترك التاريخ فارغاً والواجهة تعرض «معتمد» بلا تاريخ.
