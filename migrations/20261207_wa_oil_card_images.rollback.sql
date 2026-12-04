DROP POLICY IF EXISTS "Tenants upload own oil card images" ON storage.objects;
-- الملفات تُحذف من لوحة التخزين أولاً إن وُجدت، ثم:
DELETE FROM storage.buckets WHERE id = 'whatsapp-oil-card-images';
