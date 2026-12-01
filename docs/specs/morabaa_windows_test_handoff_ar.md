# تجربة المربع و«افتح أي ملف» على ويندوز — دليل للجلسة على حاسوب الويندوز

كُتب 2026-12-01 من جلسة الماك. الفرع: `test/morabaa-windows` (مبني على `release/2.2.44`، فيه كل العمل).
افتح هذا المجلد في Claude Code على الويندوز وقل له: «اقرأ docs/specs/morabaa_windows_test_handoff_ar.md وأكمل».

## ما بُني ولم يُجرَّب على ويندوز
1. **ناقل المربع** `assets/migration/naboo_morabaa_export.ps1` (قراءة فقط، SELECT فقط). يبحث عن القاعدة في:
   العمليات العاملة، ومفاتيح التنصيب في السجل، والاختصارات `.lnk`، ومجلدات Program Files وC:\ وD:\، ثم كل ملفات مجلد المربع (ومنها exe وdll) عن نص اتصال؛
   ونسخ SQL المنصّبة (`Instance Names\SQL` والخدمات). يشغّل خدمة المربع المتوقفة. يكتب `result.json` فيه `details` («تفاصيل للدعم»).
   المتوقع عند المربع: SQL Server 2008 R2 Express، النسخة `MorabSQLE`، القاعدة `MorabaaDB`.
2. **«افتح أي ملف»** في شاشة الانتقال، و«فتح بواسطة» لأنواع الملفات الجديدة في `windows/runner/main.cpp`.

## الخطوات
**أ. التنصيب (يقوم به صاحب المحل بنفسه):** النسخة المجانية من المربع من موقعه الرسمي، وأدخل فيه بضع مواد وزبوناً ومورداً بأسماء تبدأ بـ «اختبار-استيراد».

**ب. الناقل وحده (بلا نابو):**
```powershell
mkdir $env:TEMP\naboo_mrb_out
powershell -NoProfile -ExecutionPolicy Bypass -File assets\migration\naboo_morabaa_export.ps1 -OutDir $env:TEMP\naboo_mrb_out
Get-Content $env:TEMP\naboo_mrb_out\result.json -Encoding UTF8
```
جرّب مرتين: نافذة عادية، ثم «تشغيل كمسؤول». ثم أوقف خدمة المربع (`MSSQL$MORABSQLE`) وجرّب ثالثة: يجب أن يشغّلها أو يقول «متوقفة».
المطلوب: `ok=true` وملفات `products.csv` و`customers.csv` و`suppliers.csv` فيها بيانات الاختبار. وإلا: انسخ `details` كاملة وأصلح السكربت.

**ج. داخل نابو (بناء ويندوز من هذا الفرع):**
```powershell
flutter build windows --release --dart-define-from-file=env/prod.env
```
الانتقال ← «من برنامج المربع» ← معاينة ← حفظ ← **تراجع**. ثم «افتح أي ملف» بملف xls قديم، وdocx، وcsv عربي، وzip ← معاينة ← تراجع. ثم «فتح بواسطة ← نابو» من المستكشف لملف docx.

## قواعد
- لا نكتب في قاعدة المربع شيئاً. لا تُستعاد نسخ `.bak`.
- بيانات الاختبار تبدأ بـ «اختبار-استيراد» وتُتراجع بعد كل تجربة. لا يُكتب رمز PIN الحقيقي.
- لا تُرفع أسرار ولا `infra/hostinger`. لا نشر للخادم أو للمساعد بلا إذن صاحب المحل.
- الردود بالعربية. الحفظ في git والدفع فقط إذا طلبه صاحب المحل. سطر الختام في رسالة الحفظ:
  `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`
- اكتب النتائج في القسم 7 من `docs/specs/import_any_file_plan_ar.md`.
