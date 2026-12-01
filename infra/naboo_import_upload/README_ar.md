# صفحة رفع ملف الاستيراد naboo.fun/u

صفحة ثابتة مثل `/r/`. يفتحها صاحب المحل على الكمبيوتر (بمسح QR من الهاتف أو
بكتابة naboo.fun/u ثم الرمز)، فيرفع ملف Excel أو CSV أو نسخة البرنامج القديم
إلى الحاوية الخاصة `import-uploads`، ويصل إلى الهاتف خلال ثوانٍ.

الخادم: `migrations/20261205_import_upload.sql` و`supabase/functions/import-upload-sweep`.

## النشر

1. انسخ الملفات إلى مجلد الموقع:
   ```bash
   mkdir -p ~/Development/naboo/u && cp infra/naboo_import_upload/{index.html,app.js,upload.css} ~/Development/naboo/u/
   ```
2. في `~/Development/naboo/firebase.json`:
   - إعادة توجيه `{"source": "/u/**", "destination": "/u/index.html"}` و`{"source": "/u", "destination": "/u/index.html"}`.
   - رؤوس `/u/**` مثل `/r/**`: عدم التخزين المؤقت، و`noindex`، و`no-referrer`، و`DENY`.
3. انشر بـ Node 22:
   ```bash
   cd ~/Development/naboo && firebase deploy --only hosting
   ```
