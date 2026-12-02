# إعادة إرسال بطائق واتساب الفاشلة لمحل من السيرفر

أداة طوارئ. تُستعمل عندما تفشل بطائق محل كثيرة لسبب عام ثم يُحل السبب
(مثال 2026-12-02: «العكيل أويل سنتر»، 39 بطاقة فشلت بخطأ Meta 131042
«مشكلة دفع» من 1 إلى 2 ديسمبر، وأُعيدت كلها بعد أن دفع صاحب الحساب).

## قبل الإعادة

1. تأكد أن السبب حُل فعلاً: أعد بطاقة واحدة أولاً وانتظر 30 ثانية.
   قبول Meta الأول (`sent`) لا يكفي، فخطأ الدفع يرجع بعد ثوانٍ عبر الـ webhook.
   انتظر `delivered` أو على الأقل غياب `failed`.
2. بعد أن يحل صاحب الحساب مشكلة الدفع في Meta قد تبقى الرسائل تُرفض
   بضع دقائق (في 2026-12-02 بقيت تُرفض قرابة 5 دقائق).

## الخطوات

1. انشر الدالة:
   `supabase functions deploy wa-admin-resend-failed --project-ref rkofqwcuvbzrnmelvxhz --no-verify-jwt --use-api`
2. شغّلها من SQL. المفتاح يُقرأ من الجدول ولا يظهر لأحد:

   ```sql
   select net.http_post(
     url := 'https://rkofqwcuvbzrnmelvxhz.supabase.co/functions/v1/wa-admin-resend-failed',
     headers := jsonb_build_object('Content-Type','application/json',
       'Authorization','Bearer '||(select value from ops_edge_cron_config where key='cron_bearer')),
     body := jsonb_build_object('tenant_user_id','<tenant uuid>',
       'log_ids', jsonb_build_array('<log id>', '...')),   -- 60 كحد أقصى في الطلب
     timeout_milliseconds := 150000);
   -- النتيجة: select content from net._http_response where id = <req_id>;
   ```
3. بعد 30 ثانية افحص سجلات الإعادة (`idempotency_key like '%:resend:admin-%'`).
   عندما تصل الإعادة سَوِّ الأصل إلى `sent` حتى يختفي من قائمة الفاشلة في التطبيق:

   ```sql
   update whatsapp_message_logs o set status='sent', error=null
   from whatsapp_message_logs n
   where o.tenant_user_id='<tenant uuid>' and o.status='failed'
     and n.tenant_user_id=o.tenant_user_id
     and n.idempotency_key like '%:resend:admin-'||o.id::text
     and n.status in ('sent','delivered','read');
   ```
4. **احذف الدالة بعد الانتهاء:**
   `supabase functions delete wa-admin-resend-failed --project-ref rkofqwcuvbzrnmelvxhz`
   فهي تعمل بالمفتاح `cron_bearer` المشترك مع المهام الدورية، ولا داعي لأن تبقى مكشوفة.

## ما يجب أن تعرفه

- كل بطاقة تُخصم من محفظة المحل مرة واحدة. إعادة الطلب لنفس السجل لا تخصم مرة ثانية،
  لأن المفتاح ثابت: `oil_card:<tenant>:<order>:resend:admin-<log id>`.
- الدالة لا ترسل إلا سجلات حالتها `failed`، بنفس محتواها، وإلى نفس الرقم.
- الرصيد الذي خُصم للرسائل الفاشلة الأصلية لا يرجع تلقائياً: `wa_wallet_debit_one`
  تخصم قبل الإرسال، ولا يوجد استرجاع عند رفض Meta.
- إذا فشلت الإعادة بعد قبولها، يرجع المشغّل `wa_log_resend_failure_reverts_original`
  السجل الأصلي إلى `failed` بنفس الخطأ، فيعود إلى قائمة الفاشلة
  (migrations/20261202_wa_resend_failure_reverts_original.sql).
- مراقب واتساب (`whatsapp_tenant_dossier`) لا يحسب حالياً أخطاء Meta المسجلة في
  `whatsapp_message_logs`. في 2026-12-02 عرض المحل «سليماً» رغم 23 فشلاً في اليوم نفسه.
