/** التحقق من رمز الإدارة لدالة اسم العرض. */

/** مقارنة بزمن ثابت لا تكشف موضع الاختلاف. */
export function sameSecret(a: string, b: string): boolean {
  const enc = new TextEncoder();
  const ba = enc.encode(a);
  const bb = enc.encode(b);
  let diff = ba.length ^ bb.length;
  const n = Math.max(ba.length, bb.length);
  for (let i = 0; i < n; i++) diff |= (ba[i] ?? 0) ^ (bb[i] ?? 0);
  return diff === 0;
}

/**
 * الرمز من الترويسة فقط (x-ops-token أو Authorization). لا يُقبل في رابط
 * الطلب (?token=) لأن الروابط تُحفظ في سجلات الخوادم والوسطاء.
 */
export function opsAuthorized(
  req: Request,
  env: (name: string) => string | undefined = (n) => Deno.env.get(n),
): boolean {
  const got = req.headers.get('x-ops-token')?.trim() ||
    req.headers.get('authorization')?.replace(/^Bearer\s+/i, '').trim() ||
    '';
  if (!got) return false;

  for (const name of [
    'DISPLAY_NAME_SETUP_TOKEN',
    'OPS_MGMT_TOKEN',
    'SUPABASE_SERVICE_ROLE_KEY',
  ]) {
    const expected = env(name)?.trim();
    if (expected && sameSecret(got, expected)) return true;
  }
  return false;
}
