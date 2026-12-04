-- المرحلة 3 من docs/specs/oil_card_whatsapp_shape_plan_ar.md — وضع الصورة.
-- مخزن خاص لصورة إيصال الغيار قبل إرسالها رأساً لقالب oil_card_image_ar.
-- التطبيق يرفع في مجلد حسابه فقط؛ البوابة تقرأ بمفتاح الخدمة وتحذف الصورة
-- بعد رفعها لواتساب. لا قراءة ولا تعديل ولا حذف من التطبيق.

INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES (
  'whatsapp-oil-card-images',
  'whatsapp-oil-card-images',
  false,
  4194304,
  ARRAY['image/png', 'image/jpeg']
)
ON CONFLICT (id) DO UPDATE SET
  public = false,
  file_size_limit = EXCLUDED.file_size_limit,
  allowed_mime_types = EXCLUDED.allowed_mime_types;

DROP POLICY IF EXISTS "Tenants upload own oil card images" ON storage.objects;
CREATE POLICY "Tenants upload own oil card images"
ON storage.objects FOR INSERT
TO authenticated
WITH CHECK (
  bucket_id = 'whatsapp-oil-card-images'
  AND (storage.foldername(name))[1] = auth.uid()::text
);
