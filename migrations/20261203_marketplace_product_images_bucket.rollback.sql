-- رجوع 20261203: يحذف السياسات. الحاوية تُحذف فقط إن كانت فارغة
-- (احذف ملفاتها من لوحة Storage أولاً إن لزم).
begin;
drop policy if exists "Merchants upload product images" on storage.objects;
drop policy if exists "Merchants read own product images" on storage.objects;
drop policy if exists "Merchants update product images" on storage.objects;
drop policy if exists "Merchants delete product images" on storage.objects;
delete from storage.buckets b
 where b.id = 'marketplace-product-images'
   and not exists (select 1 from storage.objects o where o.bucket_id = b.id);
commit;
