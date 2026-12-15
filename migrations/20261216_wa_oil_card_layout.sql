-- ترتيب أسطر بطاقة الغيار النصية وأسماؤها لكل محل — المرحلة أ في
-- docs/specs/oil_card_text_custom_plan_ar.md.
--
-- التطبيق يبني الأسطر بترتيب المحل وأسمائه ويرسلها جاهزة (معاملات القالب)،
-- فلا يحتاج هذا موافقة ميتا ولا تعديل البوابة. طلب التقييم (rating_ask)
-- موجود من قبل وصار له مفتاح في الشاشة.

alter table public.wa_oil_card_settings
  add column if not exists field_order text[] not null default '{}'::text[],
  add column if not exists field_labels jsonb not null default '{}'::jsonb;

alter table public.wa_oil_card_settings
  drop constraint if exists wa_oil_card_settings_field_order_check;
alter table public.wa_oil_card_settings
  add constraint wa_oil_card_settings_field_order_check
  check (field_order <@ array[
    'car', 'odometer', 'oil', 'hyd_gear', 'hyd_power', 'filters',
    'products', 'services', 'discount', 'payment', 'employee', 'notes'
  ]::text[]);

-- كائن {مفتاح: عنوان}؛ عنوان قصير بلا أسطر جديدة (معامل ميتا سطر واحد).
create or replace function public.wa_oil_card_labels_ok(p jsonb)
returns boolean
language sql
immutable
as $$
  select jsonb_typeof(p) = 'object'
    and not exists (
      select 1 from jsonb_each(p) e
      where e.key <> all (array[
          'car', 'odometer', 'oil', 'hyd_gear', 'hyd_power', 'filters',
          'products', 'services', 'discount', 'payment', 'employee', 'notes'])
        or jsonb_typeof(e.value) <> 'string'
        or length(e.value #>> '{}') > 30
        or (e.value #>> '{}') ~ '[\r\n]'
    );
$$;

alter table public.wa_oil_card_settings
  drop constraint if exists wa_oil_card_settings_field_labels_check;
alter table public.wa_oil_card_settings
  add constraint wa_oil_card_settings_field_labels_check
  check (public.wa_oil_card_labels_ok(field_labels));
