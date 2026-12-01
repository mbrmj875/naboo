-- اختبار 20261203_purchase_units_sync_allowlist.sql — ينتهي باستثناء فلا يبقى أثر.
-- النجاح = ALL_TESTS_PASSED_ROLLED_BACK.
do $test$
declare
  missing text;
  before_count int;
begin
  select count(*) into before_count from public.sync_guard_allowed_tables;

  insert into public.sync_guard_allowed_tables (table_name)
  values
    ('price_list_unit_items'),
    ('purchase_lists'),
    ('purchase_list_lines'),
    ('purchase_cost_types'),
    ('purchase_list_costs'),
    ('purchase_cost_allocations')
  on conflict do nothing;

  select string_agg(t, ',') into missing
  from unnest(array[
    'price_list_unit_items', 'purchase_lists', 'purchase_list_lines',
    'purchase_cost_types', 'purchase_list_costs', 'purchase_cost_allocations'
  ]) t
  where not exists (
    select 1 from public.sync_guard_allowed_tables a where a.table_name = t
  );
  if missing is not null then
    raise exception 'TEST_FAIL missing %', missing;
  end if;

  -- التكرار لا يضيف صفوفاً.
  insert into public.sync_guard_allowed_tables (table_name)
  values ('purchase_lists') on conflict do nothing;
  if (select count(*) from public.sync_guard_allowed_tables) > before_count + 6 then
    raise exception 'TEST_FAIL duplicate rows';
  end if;

  -- الجداول القديمة باقية.
  if not exists (select 1 from public.sync_guard_allowed_tables where table_name = 'price_list_items') then
    raise exception 'TEST_FAIL old table removed';
  end if;

  raise exception 'ALL_TESTS_PASSED_ROLLED_BACK';
end
$test$;
