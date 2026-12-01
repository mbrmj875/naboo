/**
 * خطة الاستيراد، المرحلة 5: حذف ملفات رفع QR (الحاوية الخاصة import-uploads).
 *
 * تستدعيه مهمة pg_cron «import-upload-sweep» كل ساعة، ولا تستدعيه إلا إن وُجد
 * رمز مستهلك أو عمره 23 ساعة. يحذف ملفات الرمز عبر واجهة التخزين (الحذف
 * المباشر من storage.objects ممنوع) ثم يحذف الرمز. فلا يبقى ملف أكثر من 24 ساعة.
 *
 * Deploy: supabase functions deploy import-upload-sweep --no-verify-jwt
 * Secrets: CRON_SECRET (حارس Bearer، يرفض إن غاب).
 */

import { createClient } from 'https://esm.sh/@supabase/supabase-js@2.49.1';

const BUCKET = 'import-uploads';
const BATCH = 200;

Deno.serve(async (req) => {
  if (req.method !== 'POST') return new Response('Method Not Allowed', { status: 405 });
  const secret = (Deno.env.get('CRON_SECRET') ?? '').trim();
  if (!secret || (req.headers.get('Authorization') ?? '') !== `Bearer ${secret}`) {
    return new Response('Unauthorized', { status: 401 });
  }

  const admin = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!);
  const cutoff = new Date(Date.now() - 23 * 3600_000).toISOString();
  const { data: rows, error } = await admin
    .from('import_upload_codes')
    .select('code')
    .or(`consumed_at.not.is.null,created_at.lt.${cutoff}`)
    .limit(BATCH);
  if (error) return Response.json({ ok: false, error: error.message }, { status: 500 });

  let files = 0;
  const done: string[] = [];
  for (const { code } of (rows ?? []) as { code: string }[]) {
    const { data: list, error: lErr } = await admin.storage.from(BUCKET).list(code, { limit: 20 });
    if (lErr) continue;
    const paths = (list ?? []).map((o) => `${code}/${o.name}`);
    if (paths.length > 0) {
      const { error: rErr } = await admin.storage.from(BUCKET).remove(paths);
      if (rErr) continue;
      files += paths.length;
    }
    done.push(code);
  }
  if (done.length > 0) {
    const { error: dErr } = await admin.from('import_upload_codes').delete().in('code', done);
    if (dErr) return Response.json({ ok: false, error: dErr.message, files }, { status: 500 });
  }
  return Response.json({ ok: true, codes: done.length, files });
});
