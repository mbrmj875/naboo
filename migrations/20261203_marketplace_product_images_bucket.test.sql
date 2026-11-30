-- اختبار 20261203_marketplace_product_images_bucket.sql — ينتهي باستثناء فلا يبقى أثر.
-- النجاح = ALL_TESTS_PASSED_ROLLED_BACK.
do $test$
declare
  owner_id uuid;
  store text;
  n int;
begin
  if not exists (select 1 from storage.buckets
                 where id = 'marketplace-product-images' and public
                   and file_size_limit = 5242880) then
    raise exception 'TEST_FAIL bucket';
  end if;
  if (select count(*) from pg_policies where schemaname = 'storage' and tablename = 'objects'
        and policyname like '%product images%') <> 4 then
    raise exception 'TEST_FAIL policy count';
  end if;
  if exists (select 1 from pg_policies where schemaname = 'storage' and tablename = 'objects'
               and qual like '%marketplace-product-images%' and 'anon' = any(roles) or
                   (qual like '%marketplace-product-images%' and 'public' = any(roles))) then
    raise exception 'TEST_FAIL public listing';
  end if;

  select ms.tenant_uuid, ms.id::text into owner_id, store
    from public.marketplace_stores ms where ms.tenant_uuid is not null limit 1;
  if owner_id is null then raise exception 'TEST_SKIP no store'; end if;

  perform set_config('request.jwt.claims',
    json_build_object('sub', owner_id, 'role', 'authenticated')::text, true);
  set local role authenticated;

  -- التاجر يرفع في مجلد متجره ويقرؤه ويحدّثه.
  insert into storage.objects (bucket_id, name, owner_id)
    values ('marketplace-product-images', store || '/__test__.jpg', owner_id::text);
  select count(*) into n from storage.objects
   where bucket_id = 'marketplace-product-images' and name = store || '/__test__.jpg';
  if n <> 1 then raise exception 'TEST_FAIL own read %', n; end if;
  update storage.objects set metadata = '{"t":1}'
   where bucket_id = 'marketplace-product-images' and name = store || '/__test__.jpg';
  get diagnostics n = row_count;
  if n <> 1 then raise exception 'TEST_FAIL own update'; end if;

  -- ولا يكتب في مجلد متجر آخر.
  begin
    insert into storage.objects (bucket_id, name, owner_id)
      values ('marketplace-product-images', gen_random_uuid()::text || '/x.jpg', owner_id::text);
    raise exception 'TEST_FAIL foreign insert allowed';
  exception when insufficient_privilege then null;
  end;

  -- مستخدم آخر لا يرى ملف التاجر.
  perform set_config('request.jwt.claims',
    json_build_object('sub', gen_random_uuid(), 'role', 'authenticated')::text, true);
  select count(*) into n from storage.objects where bucket_id = 'marketplace-product-images';
  if n <> 0 then raise exception 'TEST_FAIL other user sees %', n; end if;

  -- الزائر لا يحصل على قائمة الملفات.
  reset role;
  set local role anon;
  select count(*) into n from storage.objects where bucket_id = 'marketplace-product-images';
  if n <> 0 then raise exception 'TEST_FAIL anon listing %', n; end if;
  reset role;

  raise exception 'ALL_TESTS_PASSED_ROLLED_BACK';
end
$test$;
