-- الرجوع عن 20261203_purchase_units_sync_allowlist.sql.
-- في وضع «تسجيل فقط» لا يتغير شيء للأجهزة؛ في وضع «رفض» تُرفض هذه الجداول.
begin;
delete from public.sync_guard_allowed_tables
where table_name in (
  'price_list_unit_items',
  'purchase_lists',
  'purchase_list_lines',
  'purchase_cost_types',
  'purchase_list_costs',
  'purchase_cost_allocations'
);
commit;
