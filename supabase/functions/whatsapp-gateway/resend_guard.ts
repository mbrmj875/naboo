/**
 * حارس إعادة إرسال بطاقة الغيار، يعمل قبل الخصم.
 *
 * كل جهاز يحفظ قائمة «لم يُرسل» محلياً ويعيدها وحده. حين عاد الإرسال يعمل
 * (مركز الأندلس، 2026-12-16) أعادت أربعة أجهزة البطاقات نفسها، فوصلت الزبون
 * حتى 9 نسخ وخُصمت كلها. الحارس يرفض الإعادة إن كانت البطاقة قد وصلت الرقم
 * نفسه للطلب نفسه، أو إن كانت إعادة أخرى قيد الإرسال الآن.
 */

import type { SupabaseClient } from 'https://esm.sh/@supabase/supabase-js@2.49.1';

/** نجاح سابق خلال هذه المدة يمنع الإعادة. */
export const RESEND_DONE_WINDOW_MS = 7 * 24 * 60 * 60_000;
/** إعادة أخرى في الطابور خلال هذه المدة تُعد قيد الإرسال. */
export const RESEND_IN_FLIGHT_WINDOW_MS = 2 * 60_000;

export type ResendGuardRow = {
  status: string | null;
  provider_message_id: string | null;
  created_at: string;
};

export type ResendGuardDecision = 'send' | 'already_sent' | 'in_flight';

/** قرار نقي من سجلات الطلب والرقم، حتى يُختبر بلا قاعدة. */
export function decideResend(
  rows: ResendGuardRow[],
  nowMs: number,
): ResendGuardDecision {
  let inFlight = false;
  for (const r of rows) {
    const st = String(r.status ?? '').toLowerCase();
    const at = Date.parse(r.created_at);
    if (!Number.isFinite(at)) continue;
    const age = nowMs - at;
    const wamid = String(r.provider_message_id ?? '').trim();
    if (
      (st === 'sent' || st === 'delivered' || st === 'read') && wamid &&
      age <= RESEND_DONE_WINDOW_MS
    ) {
      return 'already_sent';
    }
    if (
      (st === 'queued' || st === 'sending' || st === 'accepted') &&
      age <= RESEND_IN_FLIGHT_WINDOW_MS
    ) {
      inFlight = true;
    }
  }
  return inFlight ? 'in_flight' : 'send';
}

/**
 * يقرأ سجلات بطاقة الطلب لهذا الرقم. بلا رقم طلب لا يوجد ما يربط المحاولات،
 * فيُسمح بالإرسال. خطأ القراءة لا يوقف الإرسال، كما في send_block.
 */
export async function checkOilCardResend(
  db: SupabaseClient,
  opts: { tenantUserId: string; orderId: string; phone: string },
): Promise<ResendGuardDecision> {
  if (!opts.orderId || !opts.phone) return 'send';
  try {
    const since = new Date(Date.now() - RESEND_DONE_WINDOW_MS).toISOString();
    const { data, error } = await db
      .from('whatsapp_message_logs')
      .select('status, provider_message_id, created_at')
      .eq('tenant_user_id', opts.tenantUserId)
      .eq('template_key', 'oil_change_card')
      .eq('order_ref', opts.orderId)
      .eq('to_phone', opts.phone)
      .gte('created_at', since)
      .order('created_at', { ascending: false })
      .limit(50);
    if (error) {
      console.warn('resend_guard read failed', error.message);
      return 'send';
    }
    return decideResend((data ?? []) as ResendGuardRow[], Date.now());
  } catch (e) {
    console.warn('resend_guard read exception', e);
    return 'send';
  }
}
