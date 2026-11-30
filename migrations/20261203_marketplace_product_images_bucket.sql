-- حاوية صور منتجات السوق: التطبيق يرفع إليها (marketplace_product_image_uploader.dart)
-- لكنها غير موجودة على الخادم، فيفشل رفع صور المنتجات بصمت.
-- المسار: {store_id}/{product_global_id}.jpg ، والعرض بالرابط العام.
-- السياسات مثل حاوية صور المتاجر بعد تقوية 20261201: لا قائمة ملفات للعموم،
-- والتاجر يكتب ويقرأ في مجلد متجره فقط.
begin;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'marketplace-product-images',
  'marketplace-product-images',
  true,
  5242880,
  array['image/jpeg', 'image/png', 'image/webp']::text[]
)
on conflict (id) do update set
  public = excluded.public,
  file_size_limit = excluded.file_size_limit,
  allowed_mime_types = excluded.allowed_mime_types;

-- سياسة القراءة العامة القديمة (20260623) تكشف قائمة الملفات؛ الروابط العامة لا تحتاجها.
drop policy if exists "Public read marketplace product images" on storage.objects;

drop policy if exists "Merchants upload product images" on storage.objects;
create policy "Merchants upload product images" on storage.objects
  for insert to authenticated
  with check (
    bucket_id = 'marketplace-product-images'
    and (storage.foldername(name))[1] in (
      select ms.id::text from public.marketplace_stores ms where ms.tenant_uuid = auth.uid()
    )
  );

-- الرفع مع الاستبدال (upsert) يحتاج قراءة الملف وتحديثه.
drop policy if exists "Merchants read own product images" on storage.objects;
create policy "Merchants read own product images" on storage.objects
  for select to authenticated
  using (
    bucket_id = 'marketplace-product-images'
    and (storage.foldername(name))[1] in (
      select ms.id::text from public.marketplace_stores ms where ms.tenant_uuid = auth.uid()
    )
  );

drop policy if exists "Merchants update product images" on storage.objects;
create policy "Merchants update product images" on storage.objects
  for update to authenticated
  using (
    bucket_id = 'marketplace-product-images'
    and (storage.foldername(name))[1] in (
      select ms.id::text from public.marketplace_stores ms where ms.tenant_uuid = auth.uid()
    )
  )
  with check (
    bucket_id = 'marketplace-product-images'
    and (storage.foldername(name))[1] in (
      select ms.id::text from public.marketplace_stores ms where ms.tenant_uuid = auth.uid()
    )
  );

drop policy if exists "Merchants delete product images" on storage.objects;
create policy "Merchants delete product images" on storage.objects
  for delete to authenticated
  using (
    bucket_id = 'marketplace-product-images'
    and (storage.foldername(name))[1] in (
      select ms.id::text from public.marketplace_stores ms where ms.tenant_uuid = auth.uid()
    )
  );

commit;
