# صفحة سجل السيارة naboo.fun/c/{token}

صفحة ثابتة مثل صفحة الفاتورة `/r/`. تقرأ نسخة السيارة بالرمز من الدالة العامة
`car_public_get` (الهجرة `migrations/20261214_public_cars.sql`).

## النشر

1. انسخ الملفات إلى مجلد الموقع:
   ```bash
   mkdir -p ~/Development/naboo/c && cp infra/naboo_public_car/{index.html,app.js,car.css} ~/Development/naboo/c/
   ```
2. يجب أن يحتوي `~/Development/naboo/firebase.json` على:
   - إعادة توجيه `{"source": "/c/**", "destination": "/c/index.html"}`.
   - رؤوس `/c/**` نفسها التي لـ `/r/**`: عدم التخزين المؤقت، و`noindex`، و`no-referrer`، و`DENY`.
3. انشر بـ Node 20 أو أحدث:
   ```bash
   cd ~/Development/naboo && firebase deploy --only hosting
   ```

الخط مأخوذ من `/m/fonts/tajawal`.

## التجربة محلياً

افتح `index.html?demo=1` من خادم محلي: يعرض نسخة تجريبية بلا خادم.
