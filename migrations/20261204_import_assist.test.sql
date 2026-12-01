-- اختبار 20261204_import_assist.sql — ينتهي باستثناء فلا يبقى أثر.
-- النجاح = ALL_TESTS_PASSED_ROLLED_BACK.
do $test$
declare
  u uuid := gen_random_uuid();
  r jsonb;
  i int;
begin
  insert into auth.users (id) values (u);
  perform set_config('request.jwt.claims', json_build_object('sub', u)::text, true);

  for i in 1..30 loop
    r := public.import_assist_take();
    if not (r->>'allowed')::boolean or (r->>'used')::int <> i then
      raise exception 'TEST_FAIL call % %', i, r;
    end if;
  end loop;

  r := public.import_assist_take();
  if (r->>'allowed')::boolean then raise exception 'TEST_FAIL 31st allowed %', r; end if;
  if (select calls from public.import_assist_usage where user_id = u) <> 30 then
    raise exception 'TEST_FAIL counter moved past cap';
  end if;

  raise exception 'ALL_TESTS_PASSED_ROLLED_BACK';
end;
$test$;
