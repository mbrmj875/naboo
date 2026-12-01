-- خطة قائمة المشتريات والوحدات: جداول الجهاز الجديدة في قائمة المزامنة المسموحة.
--
-- لا أعمدة ولا جداول جديدة على الخادم: المزامنة تحمل الصفوف نصاً (JSON) في
-- النسخة الكاملة وسجل التعديلات، كما في أعمدة المنتج الجديدة.
-- الحارس اليوم في وضع «تسجيل فقط» (sync_guard_config.mode = 'log')، فالجداول
-- تصل الآن وتُكتب مخالفةً «unknown_tables». هذا الملف يضيفها للقائمة حتى لا
-- تُرفض حين يتحوّل الحارس إلى «رفض» (enforce).
--
-- الجداول:
--   price_list_unit_items      سعر كل وحدة (كرتون) في قائمة الأسعار (و6).
--   purchase_lists             قوائم المشتريات.
--   purchase_list_lines        سطورها، ومعها الوحدة المشتراة (و4).
--   purchase_cost_types        أنواع مصاريف الشراء.
--   purchase_list_costs        مصاريف القائمة.
--   purchase_cost_allocations  توزيعها على السطور.
--
-- آمن للتكرار. الرجوع: 20261203_purchase_units_sync_allowlist.rollback.sql
-- الاختبار: 20261203_purchase_units_sync_allowlist.test.sql

begin;

insert into public.sync_guard_allowed_tables (table_name)
values
  ('price_list_unit_items'),
  ('purchase_lists'),
  ('purchase_list_lines'),
  ('purchase_cost_types'),
  ('purchase_list_costs'),
  ('purchase_cost_allocations')
on conflict do nothing;

commit;
