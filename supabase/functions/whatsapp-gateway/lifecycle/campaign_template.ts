/**
 * قوالب الرسائل الجماعية (تسويقية) — ج3 في docs/specs/whatsapp_messages_hub_plan_ar.md.
 *
 * - النص العربي يُحفظ في wa_campaign_templates (من التطبيق عبر wa_campaign_template_save).
 * - هنا يُحوَّل إلى قالب ميتا: {الاسم} {المحل} {السيارة} {العرض} → {{1}}… بترتيب الظهور،
 *   فئة MARKETING، تذييل «للإيقاف أرسل: إيقاف»، ويُرفع لرقم المحل الخاص فقط.
 * - اسم القالب عند ميتا = mk_<أول 8 من المحل>_<بصمة النص>: تعديل النص = قالب جديد،
 *   والعودة لنص سابق تعيد نفس الاسم (المعتمد يبقى معتمداً).
 * - ج2 (مهمة الإرسال) تستعمل compileCampaignTemplate نفسها لترتيب القيم.
 */

import type { SupabaseClient } from 'https://esm.sh/@supabase/supabase-js@2.49.1';
import {
  getWhatsAppProvider,
  parseTransportId,
} from '../providers/registry.ts';
import { writeClient } from '../admin_client.ts';

export const CAMPAIGN_FOOTER_AR = 'للإيقاف أرسل: إيقاف';

export type CampaignParamKey = 'customer' | 'shop' | 'car' | 'offer';

const CAMPAIGN_TOKENS: { token: string; key: CampaignParamKey; example: string }[] = [
  { token: '{الاسم}', key: 'customer', example: 'أحمد' },
  { token: '{المحل}', key: 'shop', example: 'مركز النور لتبديل الزيت' },
  { token: '{السيارة}', key: 'car', example: 'تويوتا كامري' },
  { token: '{العرض}', key: 'offer', example: 'خصم 10% على تبديل الزيت هذا الأسبوع' },
];

export type CompiledCampaignTemplate = {
  /** نص ميتا بـ {{n}}. */
  body: string;
  /** ترتيب القيم: paramKeys[i] تملأ {{i+1}}. */
  paramKeys: CampaignParamKey[];
  examples: string[];
};

export type CampaignTemplateProblem =
  | 'empty'
  | 'too_long'
  | 'raw_braces'
  | 'starts_with_variable'
  | 'ends_with_variable'
  | 'adjacent_variables'
  | 'unknown_token'
  | 'too_many_variables';

/** مشاكل ميتا المعروفة في النص قبل رفعه — رسالة واضحة بدل رفض بعد ساعات. */
export function campaignTemplateProblem(arabic: string): CampaignTemplateProblem | null {
  const text = String(arabic ?? '').trim();
  if (!text) return 'empty';
  if (text.length > 900) return 'too_long';
  if (text.includes('{{') || text.includes('}}')) return 'raw_braces';
  const known = new Set(CAMPAIGN_TOKENS.map((t) => t.token));
  for (const m of text.matchAll(/\{[^{}\n]{1,20}\}/g)) {
    if (!known.has(m[0])) return 'unknown_token';
  }
  const compiled = compileCampaignTemplate(text);
  if (/^\{\{\d+\}\}/.test(compiled.body)) return 'starts_with_variable';
  if (/\{\{\d+\}\}[\s.!،؟?]*$/.test(compiled.body)) return 'ends_with_variable';
  if (/\{\{\d+\}\}\s*\{\{\d+\}\}/.test(compiled.body)) return 'adjacent_variables';
  // ميتا ترفض قالباً متغيراته كثيرة مقارنة بنصه.
  const words = compiled.body.replace(/\{\{\d+\}\}/g, ' ').split(/\s+/).filter(Boolean).length;
  const vars = (compiled.body.match(/\{\{\d+\}\}/g) ?? []).length;
  if (vars > 0 && words < vars * 2) return 'too_many_variables';
  return null;
}

export function campaignProblemMessageAr(p: CampaignTemplateProblem): string {
  switch (p) {
    case 'empty':
      return 'اكتب نص الرسالة أولاً.';
    case 'too_long':
      return 'النص طويل — 900 حرف كحد أقصى.';
    case 'raw_braces':
      return 'استخدم أزرار الإضافة ({الاسم}، {المحل}…) لا الأقواس الإنجليزية.';
    case 'starts_with_variable':
      return 'واتساب يرفض نصاً يبدأ بمتغير. ابدأ بكلمة، مثل «مرحباً {الاسم}».';
    case 'ends_with_variable':
      return 'واتساب يرفض نصاً ينتهي بمتغير. أضف جملة في النهاية، مثل «ننتظر زيارتك».';
    case 'adjacent_variables':
      return 'ضع كلمة بين كل متغيرين.';
    case 'unknown_token':
      return 'في النص متغير غير معروف. المتاح: {الاسم} {المحل} {السيارة} {العرض}.';
    case 'too_many_variables':
      return 'المتغيرات كثيرة مقارنة بالنص. أضف كلمات أكثر.';
  }
}

/** يرقّم المتغيرات المستخدمة بترتيب أول ظهور. نفس المتغير مرتين = نفس الرقم. */
export function compileCampaignTemplate(arabic: string): CompiledCampaignTemplate {
  let body = String(arabic ?? '').replace(/\r\n/g, '\n').replace(/\n{3,}/g, '\n\n').trim();
  const order = CAMPAIGN_TOKENS
    .map((t) => ({ ...t, at: body.indexOf(t.token) }))
    .filter((t) => t.at >= 0)
    .sort((a, b) => a.at - b.at);
  const paramKeys: CampaignParamKey[] = [];
  const examples: string[] = [];
  order.forEach((t, i) => {
    body = body.split(t.token).join(`{{${i + 1}}}`);
    paramKeys.push(t.key);
    examples.push(t.example);
  });
  return { body, paramKeys, examples };
}

/** القيم بترتيب القالب — فارغة تُستبدل بكلمة عامة حتى لا ترفض ميتا الإرسال. */
export function campaignParamValues(
  compiled: Pick<CompiledCampaignTemplate, 'paramKeys'>,
  values: Partial<Record<CampaignParamKey, string | null | undefined>>,
): string[] {
  const fallback: Record<CampaignParamKey, string> = {
    customer: 'زبوننا العزيز',
    shop: 'المحل',
    car: 'سيارتك',
    offer: '',
  };
  return compiled.paramKeys.map((k) => {
    const v = String(values[k] ?? '').replace(/[\n\t]+/g, ' ').replace(/ {4,}/g, ' ').trim();
    return v || fallback[k];
  });
}

/** بصمة قصيرة ثابتة للنص (FNV-1a) — تكفي لتمييز نسخ نص المحل. */
export function campaignBodyHash(arabic: string): string {
  let h = 0x811c9dc5;
  const s = compileCampaignTemplate(arabic).body;
  for (let i = 0; i < s.length; i++) {
    h ^= s.charCodeAt(i);
    h = Math.imul(h, 0x01000193) >>> 0;
  }
  return h.toString(36).padStart(7, '0').slice(-7);
}

export function campaignMetaName(tenantUserId: string, arabic: string): string {
  const t = tenantUserId.replace(/-/g, '').slice(0, 8).toLowerCase();
  return `mk_${t}_${campaignBodyHash(arabic)}`;
}

type TemplateRow = {
  id: string;
  tenant_user_id: string;
  body_ar: string;
  status: string;
  meta_name: string | null;
  archived_at: string | null;
};

async function ownNumberGate(
  db: SupabaseClient,
  tenantUserId: string,
): Promise<{ ok: true; wabaId: string; providerId: string } | { ok: false; message_ar: string; error: string }> {
  const { data: gate } = await db
    .from('tenant_whatsapp_gateways')
    .select('whatsapp_provider, cloud_waba_id')
    .eq('user_id', tenantUserId)
    .maybeSingle();
  const providerId = parseTransportId(gate?.whatsapp_provider);
  const wabaId = String(gate?.cloud_waba_id ?? '').trim();
  // نفس قاعدة wa_campaign_own_number على السيرفر.
  if (providerId !== 'cloud_api' || !wabaId) {
    return {
      ok: false,
      error: 'shared_number',
      message_ar: 'الرسائل الجماعية تحتاج رقم واتساب خاصاً بمحلك (ليس رقم نابو المشترك).',
    };
  }
  return { ok: true, wabaId, providerId };
}

export type CampaignSubmitResult = {
  ok: boolean;
  status?: 'pending' | 'approved' | 'rejected';
  meta_name?: string;
  error?: string;
  message_ar?: string;
};

/** يرفع قالب المحل لميتا (أو يعيد حالته إن كان مرفوعاً بنفس النص). */
export async function submitCampaignTemplate(
  supabase: SupabaseClient,
  tenantUserId: string,
  templateId: string,
): Promise<CampaignSubmitResult> {
  const db = writeClient(supabase);
  const { data: row } = await db
    .from('wa_campaign_templates')
    .select('id, tenant_user_id, body_ar, status, meta_name, archived_at')
    .eq('id', templateId)
    .eq('tenant_user_id', tenantUserId)
    .maybeSingle() as { data: TemplateRow | null };
  if (!row || row.archived_at) {
    return { ok: false, error: 'template_not_found', message_ar: 'القالب غير موجود.' };
  }

  const problem = campaignTemplateProblem(row.body_ar);
  if (problem) {
    return { ok: false, error: problem, message_ar: campaignProblemMessageAr(problem) };
  }

  const gate = await ownNumberGate(db, tenantUserId);
  if (!gate.ok) return { ok: false, error: gate.error, message_ar: gate.message_ar };

  const provider = getWhatsAppProvider(gate.providerId as never);
  if (!provider?.capabilities.supportsTemplates) {
    return { ok: false, error: 'no_templates', message_ar: 'طريقة الربط لا تدعم القوالب.' };
  }

  const compiled = compileCampaignTemplate(row.body_ar);
  const metaName = campaignMetaName(tenantUserId, row.body_ar);
  const ensured = await provider.ensureTemplate({
    tenantUserId,
    wabaId: gate.wabaId,
    templateName: metaName,
    language: 'ar',
    category: 'marketing',
    bodyText: compiled.body,
    exampleBodyParams: compiled.examples,
    footerText: CAMPAIGN_FOOTER_AR,
  });

  let status: 'pending' | 'approved' | 'rejected' = 'pending';
  let reason: string | null = null;
  if (!ensured.ok) {
    status = 'rejected';
    reason = ensured.detail ?? 'meta_rejected';
  } else if (ensured.status === 'approved' || ensured.status === 'rejected') {
    status = ensured.status;
  }

  await db.from('wa_campaign_templates').update({
    meta_name: metaName,
    status,
    reject_reason: status === 'rejected' ? (reason ?? 'رفضته ميتا') : null,
    updated_at: new Date().toISOString(),
  }).eq('id', row.id).eq('tenant_user_id', tenantUserId);

  if (status === 'rejected') {
    return {
      ok: false,
      status,
      meta_name: metaName,
      error: 'meta_rejected',
      message_ar: `رفضت ميتا القالب: ${reason ?? ''}`.trim(),
    };
  }
  return {
    ok: true,
    status,
    meta_name: metaName,
    message_ar: status === 'approved'
      ? 'القالب معتمد وجاهز للإرسال.'
      : 'أُرسل القالب لمراجعة واتساب. تصل الموافقة عادة خلال دقائق إلى يوم.',
  };
}

/** يحدّث من ميتا حالة قوالب المحل المرفوعة وغير النهائية (أو كلها إن all). */
export async function refreshCampaignTemplateStatuses(
  supabase: SupabaseClient,
  tenantUserId: string,
  opts: { all?: boolean } = {},
): Promise<{ ok: boolean; checked: number; changed: number }> {
  const db = writeClient(supabase);
  const gate = await ownNumberGate(db, tenantUserId);
  if (!gate.ok) return { ok: false, checked: 0, changed: 0 };
  const provider = getWhatsAppProvider(gate.providerId as never);
  if (!provider) return { ok: false, checked: 0, changed: 0 };

  let q = db
    .from('wa_campaign_templates')
    .select('id, meta_name, status')
    .eq('tenant_user_id', tenantUserId)
    .is('archived_at', null)
    .not('meta_name', 'is', null);
  if (!opts.all) q = q.eq('status', 'pending');
  const { data: rows } = await q.limit(30);

  let changed = 0;
  for (const r of (rows ?? []) as { id: string; meta_name: string; status: string }[]) {
    const remote = await provider.getTemplateStatus({
      tenantUserId,
      wabaId: gate.wabaId,
      templateName: r.meta_name,
      language: 'ar',
    });
    if (!remote.ok || remote.status === 'unknown') continue;
    const next = remote.status === 'none' ? 'draft' : remote.status;
    if (next === r.status) continue;
    await db.from('wa_campaign_templates').update({
      status: next,
      reject_reason: next === 'rejected' ? 'رفضته ميتا — عدّل النص وأعد الإرسال.' : null,
      updated_at: new Date().toISOString(),
    }).eq('id', r.id);
    changed++;
  }
  return { ok: true, checked: (rows ?? []).length, changed };
}
