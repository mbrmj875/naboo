-- اختبار 20261205_import_upload.sql — ينتهي باستثناء فلا يبقى أثر.
-- النجاح = ALL_TESTS_PASSED_ROLLED_BACK.
do $test$
declare
  u uuid := gen_random_uuid();
  other uuid := gen_random_uuid();
  r jsonb;
  c text;
  c2 text;
  ok boolean;
  i int;
begin
  insert into auth.users (id) values (u), (other);
  perform set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated')::text, true);

  r := public.import_upload_create();
  c := r->>'code';
  if c !~ '^[A-HJ-NP-Z2-9]{8}$' then raise exception 'TEST_FAIL code %', r; end if;

  r := public.import_upload_status(c);
  if r->>'state' <> 'waiting' then raise exception 'TEST_FAIL waiting %', r; end if;

  -- قبل الرفع: لا تأكيد.
  r := public.import_upload_done(c, 'x.xlsx');
  if r->>'error' <> 'no_file' then raise exception 'TEST_FAIL done before file %', r; end if;

  -- رفع بالمفتاح العام عبر سياسة الحاوية.
  set local role anon;
  insert into storage.objects (bucket_id, name) values ('import-uploads', c || '/file.xlsx');
  -- رفع ثانٍ بالرمز نفسه يُرفض.
  ok := false;
  begin
    insert into storage.objects (bucket_id, name) values ('import-uploads', c || '/file.csv');
  exception when insufficient_privilege or check_violation then ok := true;
  end;
  if not ok then raise exception 'TEST_FAIL second upload accepted'; end if;
  -- اسم غير مسموح يُرفض.
  ok := false;
  begin
    insert into storage.objects (bucket_id, name) values ('import-uploads', 'ABCDEFGH/x.exe');
  exception when insufficient_privilege or check_violation then ok := true;
  end;
  if not ok then raise exception 'TEST_FAIL bad name accepted'; end if;
  -- المجهول لا يقرأ.
  if exists (select 1 from storage.objects where bucket_id = 'import-uploads') then
    raise exception 'TEST_FAIL anon can read';
  end if;

  r := public.import_upload_done(c, 'زبائن قديمة.xlsx');
  if not (r->>'ok')::boolean then raise exception 'TEST_FAIL done %', r; end if;
  r := public.import_upload_done(c, 'again.xlsx');
  if r->>'error' <> 'used' then raise exception 'TEST_FAIL used code accepted %', r; end if;
  reset role;

  -- صاحب الرمز يرى الملف، وغيره لا.
  set local role authenticated;
  r := public.import_upload_status(c);
  if r->>'state' <> 'ready' or r->>'file_name' <> 'زبائن قديمة.xlsx'
     or r->>'path' <> c || '/file.xlsx' then
    raise exception 'TEST_FAIL ready %', r;
  end if;
  if not exists (select 1 from storage.objects where bucket_id = 'import-uploads' and name = c || '/file.xlsx') then
    raise exception 'TEST_FAIL owner cannot read';
  end if;
  perform set_config('request.jwt.claims', json_build_object('sub', other, 'role', 'authenticated')::text, true);
  if exists (select 1 from storage.objects where bucket_id = 'import-uploads') then
    raise exception 'TEST_FAIL other user can read';
  end if;
  r := public.import_upload_status(c);
  if r->>'state' <> 'not_found' then raise exception 'TEST_FAIL other sees status %', r; end if;
  perform set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated')::text, true);

  perform public.import_upload_consume(c);
  reset role;
  if (select consumed_at from public.import_upload_codes where code = c) is null then
    raise exception 'TEST_FAIL consume';
  end if;

  -- رمز منتهٍ: لا رفع ولا تأكيد.
  r := public.import_upload_create();
  c2 := r->>'code';
  update public.import_upload_codes set expires_at = now() - interval '1 minute' where code = c2;
  if public.import_upload_can_write(c2) then raise exception 'TEST_FAIL expired writable'; end if;
  r := public.import_upload_status(c2);
  if r->>'state' <> 'expired' then raise exception 'TEST_FAIL expired state %', r; end if;

  -- السقف: 10 في الساعة.
  for i in 3..10 loop
    r := public.import_upload_create();
    if r ? 'error' then raise exception 'TEST_FAIL early cap at % %', i, r; end if;
  end loop;
  r := public.import_upload_create();
  if r->>'error' <> 'rate' then raise exception 'TEST_FAIL cap %', r; end if;

  -- أسباب الرفض: رموز وأعداد فقط، ومجموع يومي.
  set local role authenticated;
  perform public.import_report_rejects('customer', 'xlsx', 120, '{"no_name": 3, "dup_phone_in_file": 2, "bad key!": 9, "x": "نص"}'::jsonb);
  perform public.import_report_rejects('customer', 'xlsx', 30, '{"no_name": 1}'::jsonb);
  perform public.import_report_rejects('evil', 'xlsx', 30, '{"no_name": 1}'::jsonb);
  reset role;
  if (select rows_count from public.import_reject_stats
       where entity = 'customer' and reason = 'no_name' and day = (now() at time zone 'Asia/Baghdad')::date) < 4 then
    raise exception 'TEST_FAIL reject stats no_name';
  end if;
  if (select imports from public.import_reject_stats
       where entity = 'customer' and reason = '_total' and day = (now() at time zone 'Asia/Baghdad')::date) < 2 then
    raise exception 'TEST_FAIL reject stats total';
  end if;
  if exists (select 1 from public.import_reject_stats where reason in ('bad key!', 'x') or entity = 'evil') then
    raise exception 'TEST_FAIL bad reasons stored';
  end if;

  raise exception 'ALL_TESTS_PASSED_ROLLED_BACK';
end;
$test$;
