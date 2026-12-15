/**
 * نص صاحب المحل الخاص لرسائل واتساب التلقائية: بطاقة الغيار وتذكير الدين.
 * الخطة: docs/specs/oil_card_text_custom_plan_ar.md (§8 البند 2).
 *
 * - صاحب المحل يكتب الرسالة كاملة بأزرار متغيرات ({الاسم} {المحل} …).
 * - تُحوَّل لقالب «خدمي» باسم خاص بالمحل والنص: oc_<محل>_<بصمة> أو dr_<محل>_<بصمة>،
 *   ويُرفع على حساب واتساب الرسمي للمحل (رقمه الخاص أو رقم نابو المشترك)
 *   كما يُرفع قالب التذكير الخاص oil_fu_… اليوم.
 * - لكل نوع (بطاقة الغيار، تذكير الدين، تذكير الغيار) قائمة قوالب يبنيها المحل،
 *   حتى 5 لكل نوع، كل واحد يمر بموافقة ميتا؛ لا قوالب بلا ربط رسمي.
 * - لا انتقال تلقائي: wa_message_choice هو المستعمل، ويتغير باختيار المالك فقط
 *   (choose_custom_text). الخطة §10 (قرار المالك 2026-12-15).
 */

import type { SupabaseClient } from 'https://esm.sh/@supabase/supabase-js@2.49.1';
import {
  getWhatsAppProvider,
  isOfficialTemplateTransport,
  parseTransportId,
} from '../providers/registry.ts';
import { writeClient } from '../admin_client.ts';
import { resolveGraphAccessToken } from '../cloud_api.ts';
import { sharedSenderConfig } from '../shared_sender.ts';
import { isMetaRateLimited } from './template_lifecycle_service.ts';
import { buildFollowupSpecFromArabic } from './followup_template.ts';
import type { DefaultTemplateSpec } from './default_template_registry.ts';
import { buildOilCardLines, loadOilCardHiddenFields } from './oil_card_lines.ts';

export type CustomTextKind = 'oil_card' | 'debt' | 'followup';

export const CUSTOM_TEXT_KINDS: CustomTextKind[] = ['oil_card', 'debt', 'followup'];

/** حد قوالب المحل لكل نوع (حد قوالب ميتا على الرقم المشترك) — قرار المالك 2026-12-15. */
export const CUSTOM_TEXT_MAX_PER_KIND = 5;

type Token = { token: string; key: string; example: string; fallback: string };

/** المتغيرات لكل نوع. key = مفتاح المعامل كما يرسله التطبيق/البوابة. */
export const CUSTOM_TEXT_TOKENS: Record<CustomTextKind, Token[]> = {
  oil_card: [
    { token: '{الاسم}', key: 'customer', example: 'أحمد', fallback: 'عميلنا الكريم' },
    { token: '{المحل}', key: 'shop', example: 'مركز النور', fallback: 'المحل' },
    { token: '{السيارة}', key: 'car', example: 'تويوتا كامري', fallback: 'سيارتك' },
    { token: '{اللوحة}', key: 'plate', example: '12345 بغداد', fallback: '-' },
    { token: '{العداد}', key: 'odo_current', example: '148000 كم', fallback: '-' },
    { token: '{الغيار_القادم}', key: 'odo_next', example: '153000 كم', fallback: '-' },
    { token: '{الزيت}', key: 'oil', example: 'توتال 10W40 4 لتر', fallback: '-' },
    { token: '{الإجمالي}', key: 'total', example: '35,000 د.ع', fallback: '-' },
    { token: '{المتبقي}', key: 'remaining', example: 'لا شيء', fallback: 'لا شيء' },
    { token: '{الفني}', key: 'employee', example: 'علي', fallback: '-' },
    {
      token: '{التفاصيل}',
      key: 'details',
      example: '🛢️ *الزيت:* توتال 10W40 · 🔧 *الفلتر:* فلتر تويوتا',
      fallback: '-',
    },
  ],
  debt: [
    { token: '{الاسم}', key: 'customer', example: 'أحمد', fallback: 'عميلنا الكريم' },
    { token: '{المحل}', key: 'shop', example: 'مركز النور', fallback: 'المحل' },
    { token: '{المبلغ}', key: 'amount', example: '75,000 د.ع', fallback: '-' },
    { token: '{منذ}', key: 'since', example: '1/10/2026', fallback: '-' },
  ],
  // مطابقة لقالب التذكير القديم oil_fu_… (followup_template.ts).
  followup: [
    { token: '{الاسم}', key: 'customer', example: 'أحمد', fallback: 'عميلنا الكريم' },
    { token: '{المحل}', key: 'shop', example: 'مركز النور', fallback: 'المحل' },
    { token: '{السيارة}', key: 'car', example: 'تويوتا', fallback: 'سيارتك' },
    { token: '{آخر_قراءة}', key: 'odo_current', example: '148000 كم', fallback: '-' },
    { token: '{القراءة_اللاحقة}', key: 'odo_next', example: '153000 كم', fallback: '-' },
    { token: '{تاريخ_الغيار}', key: 'visit_date', example: '22-10-2026', fallback: '-' },
  ],
};

export type CustomTextProblem =
  | 'empty'
  | 'too_long'
  | 'raw_braces'
  | 'unknown_token'
  | 'starts_with_variable'
  | 'ends_with_variable'
  | 'adjacent_variables'
  | 'too_many_variables'
  | 'promo_words';

const MAX_LEN = 900;
/** الرسالة بعد التعبئة: حد ميتا 1024، نترك هامشاً. */
const HYDRATED_BUDGET = 1000;

/** كلمات ترويج تجعل ميتا تحوّل القالب لتسويقي (أغلى أو يُوقف على رقم نابو). */
const PROMO_WORDS = ['خصم', 'تخفيض', 'مجان', 'هدية', 'هدايا', 'تنزيلات', 'عرض', 'عروض'];

export function customTextHasPromo(text: string): boolean {
  const words = text.replace(/[{}*_~.,،!؟?:\n]/g, ' ').split(/\s+/).filter(Boolean);
  return words.some((w) => {
    const bare = w.replace(/^(وال|بال|فال|لل|ال|و|ب|ف)/, '');
    return PROMO_WORDS.some((p) =>
      p === 'عرض' || p === 'عروض' ? bare === p : bare.includes(p)
    );
  });
}

export type CompiledCustomText = {
  body: string;
  paramKeys: string[];
  examples: string[];
};

/** يرقّم المتغيرات بترتيب أول ظهور؛ نفس المتغير مرتين = نفس الرقم. */
export function compileCustomText(kind: CustomTextKind, arabic: string): CompiledCustomText {
  let body = String(arabic ?? '').replace(/\r\n/g, '\n').replace(/\n{3,}/g, '\n\n').trim();
  const order = CUSTOM_TEXT_TOKENS[kind]
    .map((t) => ({ ...t, at: body.indexOf(t.token) }))
    .filter((t) => t.at >= 0)
    .sort((a, b) => a.at - b.at);
  const paramKeys: string[] = [];
  const examples: string[] = [];
  order.forEach((t, i) => {
    body = body.split(t.token).join(`{{${i + 1}}}`);
    paramKeys.push(t.key);
    examples.push(t.example);
  });
  return { body, paramKeys, examples };
}

export function customTextProblem(kind: CustomTextKind, arabic: string): CustomTextProblem | null {
  const text = String(arabic ?? '').trim();
  if (!text) return 'empty';
  if (text.length > MAX_LEN) return 'too_long';
  if (text.includes('{{') || text.includes('}}')) return 'raw_braces';
  const known = new Set(CUSTOM_TEXT_TOKENS[kind].map((t) => t.token));
  for (const m of text.matchAll(/\{[^{}\n]{1,24}\}/g)) {
    if (!known.has(m[0])) return 'unknown_token';
  }
  const c = compileCustomText(kind, text);
  if (/^\{\{\d+\}\}/.test(c.body)) return 'starts_with_variable';
  if (/\{\{\d+\}\}[\s.!،؟?✨🙏]*$/.test(c.body)) return 'ends_with_variable';
  if (/\{\{\d+\}\}\s*\{\{\d+\}\}/.test(c.body)) return 'adjacent_variables';
  const words = c.body.replace(/\{\{\d+\}\}/g, ' ').split(/\s+/).filter(Boolean).length;
  const vars = (c.body.match(/\{\{\d+\}\}/g) ?? []).length;
  if (vars > 0 && words < vars * 2) return 'too_many_variables';
  if (customTextHasPromo(text)) return 'promo_words';
  return null;
}

export function customTextProblemAr(kind: CustomTextKind, p: CustomTextProblem): string {
  const tokens = CUSTOM_TEXT_TOKENS[kind].map((t) => t.token).join(' ');
  switch (p) {
    case 'empty':
      return 'اكتب نص الرسالة أولاً.';
    case 'too_long':
      return `النص طويل — ${MAX_LEN} حرف كحد أقصى.`;
    case 'raw_braces':
      return 'استخدم أزرار الإضافة لا الأقواس الإنجليزية.';
    case 'unknown_token':
      return `في النص متغير غير معروف. المتاح: ${tokens}`;
    case 'starts_with_variable':
      return 'واتساب يرفض نصاً يبدأ بمتغير. ابدأ بكلمة، مثل «مرحباً {الاسم}».';
    case 'ends_with_variable':
      return 'واتساب يرفض نصاً ينتهي بمتغير. أضف جملة في النهاية، مثل «شكراً لكم».';
    case 'adjacent_variables':
      return 'ضع كلمة بين كل متغيرين.';
    case 'too_many_variables':
      return 'المتغيرات كثيرة مقارنة بالنص. أضف كلمات أكثر.';
    case 'promo_words':
      return 'احذف كلمات الترويج (خصم، عرض، تخفيض، مجاناً، هدية): واتساب يحوّل الرسالة لإعلان فتتوقف أو يغلو سعرها. للعروض استعمل الرسائل الجماعية.';
  }
}

/** بصمة قصيرة ثابتة للنص المحوَّل (FNV-1a). */
export function customTextHash(kind: CustomTextKind, arabic: string): string {
  let h = 0x811c9dc5;
  const s = `${kind}|${compileCustomText(kind, arabic).body}`;
  for (let i = 0; i < s.length; i++) {
    h ^= s.charCodeAt(i);
    h = Math.imul(h, 0x01000193) >>> 0;
  }
  return h.toString(36).padStart(7, '0').slice(-7);
}

export function customTextMetaName(
  kind: CustomTextKind,
  tenantUserId: string,
  arabic: string,
): string {
  const t = tenantUserId.replace(/-/g, '').slice(0, 8).toLowerCase();
  const prefix = kind === 'oil_card' ? 'oc' : kind === 'debt' ? 'dr' : 'fu';
  return `${prefix}_${t}_${customTextHash(kind, arabic)}`;
}

export function customTextTemplateKey(kind: CustomTextKind): string {
  return kind === 'oil_card' ? 'oil_card_custom' : kind === 'debt' ? 'debt_custom' : 'followup_custom';
}

/** قالب التذكير القديم: نصه في wa_oil_followup_rules وترقيمه بترتيب ثابت. */
export function isLegacyFollowupName(name: string | null | undefined): boolean {
  return String(name ?? '').startsWith('oil_fu_');
}

export function customTextSpec(
  kind: CustomTextKind,
  name: string,
  arabic: string,
): DefaultTemplateSpec {
  const c = compileCustomText(kind, arabic);
  return {
    // deno-lint-ignore no-explicit-any
    key: customTextTemplateKey(kind) as any,
    name,
    language: 'ar',
    category: 'utility',
    bodyText: c.body,
    paramKeys: c.paramKeys,
    exampleBodyParams: c.examples,
  };
}

function clean(v: unknown): string {
  const s = String(v ?? '').replace(/[\r\n\t]+/g, ' · ').replace(/ {4,}/g, ' ').trim();
  return s === '-' ? '' : s;
}

/**
 * قيم المتغيرات المحسوبة في البوابة: {الزيت} من الماركة واللزوجة والحجم،
 * و{التفاصيل} أسطر البطاقة (بترتيب المحل وأسمائه، بلا المخفي) في سطر واحد.
 * [details] يُقص حتى تبقى الرسالة كلها تحت حد ميتا.
 */
export function customTextValues(
  kind: CustomTextKind,
  spec: Pick<DefaultTemplateSpec, 'bodyText' | 'paramKeys'>,
  source: Record<string, string>,
  hiddenFields: Iterable<string> = [],
): Record<string, string> {
  const tokens = CUSTOM_TEXT_TOKENS[kind];
  const out: Record<string, string> = {};
  for (const t of tokens) out[t.key] = clean(source[t.key]) || t.fallback;
  if (kind === 'oil_card') {
    const oil = [source.oil_brand, source.oil_grade, source.oil_size].map(clean).filter(Boolean)
      .join(' ');
    out.oil = oil || '-';
    if (spec.paramKeys.includes('details')) {
      const lines = buildOilCardLines(source, hiddenFields).map(clean).filter(Boolean);
      const fixed = spec.bodyText.replace(/\{\{\d+\}\}/g, '').length +
        spec.paramKeys.filter((k) => k !== 'details').reduce((n, k) => n + out[k].length, 0);
      const budget = Math.max(40, HYDRATED_BUDGET - fixed);
      let details = lines.join(' · ') || '-';
      if (details.length > budget) details = `${details.slice(0, budget - 1)}…`;
      out.details = details;
    }
  }
  return out;
}

type Row = {
  id: string;
  tenant_user_id: string;
  kind: CustomTextKind;
  title: string | null;
  body_ar: string;
  meta_name: string;
  status: string;
  last_error: string | null;
  created_at: string;
  updated_at: string;
};

type Choice = { kind: CustomTextKind; custom_text_id: string | null };

async function gateFor(db: SupabaseClient, tenantUserId: string) {
  const { data: gate } = await db
    .from('tenant_whatsapp_gateways')
    .select('whatsapp_provider, cloud_waba_id')
    .eq('user_id', tenantUserId)
    .maybeSingle();
  const providerId = parseTransportId(gate?.whatsapp_provider);
  const own = String(gate?.cloud_waba_id ?? '').trim();
  return {
    providerId,
    official: isOfficialTemplateTransport(providerId),
    wabaId: providerId === 'dualhook' ? (sharedSenderConfig()?.wabaId ?? own) : own,
  };
}

export type CustomTextResult = {
  ok: boolean;
  status?: string;
  id?: string;
  error?: string;
  message_ar?: string;
};

const RATE_LIMITED = 'meta_rate_limited';

const NOT_OFFICIAL_AR =
  'قوالب المحل تمر بموافقة ميتا، فتحتاج ربط واتساب الرسمي. حتى ذلك تُرسل الرسالة الجاهزة.';

/**
 * يبني قالباً جديداً من نص المحل ويرفعه لميتا. لا يُستعمل حتى توافق ميتا
 * ثم يختاره المالك بنفسه (chooseCustomTextFor)؛ المختار الحالي يبقى يُرسل.
 */
export async function submitCustomText(
  supabase: SupabaseClient,
  tenantUserId: string,
  kind: CustomTextKind,
  arabic: string,
  title?: string | null,
): Promise<CustomTextResult> {
  if (!CUSTOM_TEXT_KINDS.includes(kind)) {
    return { ok: false, error: 'bad_kind', message_ar: 'نوع الرسالة غير معروف.' };
  }
  const text = String(arabic ?? '').replace(/\r\n/g, '\n').trim();
  const problem = customTextProblem(kind, text);
  if (problem) {
    return { ok: false, error: problem, message_ar: customTextProblemAr(kind, problem) };
  }
  const db = writeClient(supabase);
  const gate = await gateFor(db, tenantUserId);
  if (!gate.official) return { ok: false, error: 'not_official', message_ar: NOT_OFFICIAL_AR };
  const provider = getWhatsAppProvider(gate.providerId);
  if (!provider?.capabilities.supportsTemplates || !gate.wabaId) {
    return {
      ok: false,
      error: 'no_waba',
      message_ar: 'الرقم غير مربوط بحساب واتساب رسمي. أكمل الربط ثم أعد الإرسال.',
    };
  }

  const name = customTextMetaName(kind, tenantUserId, text);
  const { data: same } = await db
    .from('wa_custom_texts')
    .select('id, status')
    .eq('tenant_user_id', tenantUserId)
    .eq('meta_name', name)
    .maybeSingle();
  if (same) {
    return {
      ok: false,
      id: String(same.id),
      status: String(same.status),
      error: 'duplicate',
      message_ar: 'هذا النص موجود في قوالبك من قبل.',
    };
  }
  const { count } = await db
    .from('wa_custom_texts')
    .select('id', { count: 'exact', head: true })
    .eq('tenant_user_id', tenantUserId)
    .eq('kind', kind);
  if ((count ?? 0) >= CUSTOM_TEXT_MAX_PER_KIND) {
    return {
      ok: false,
      error: 'limit',
      message_ar: `لديك ${CUSTOM_TEXT_MAX_PER_KIND} قوالب لهذه الرسالة، وهو الحد. احذف قالباً لا تستعمله ثم أضف الجديد.`,
    };
  }

  const spec = customTextSpec(kind, name, text);
  const ensured = await provider.ensureTemplate({
    tenantUserId,
    wabaId: gate.wabaId,
    templateName: spec.name,
    language: spec.language,
    category: spec.category,
    bodyText: spec.bodyText,
    exampleBodyParams: spec.exampleBodyParams,
  });
  // زحام ميتا (#80008) ليس رفضاً: يبقى «قيد المراجعة» ويُعاد إرساله عند فتح القائمة.
  const busy = !ensured.ok && isMetaRateLimited(ensured.detail);
  let status: string = ensured.ok ? (ensured.status ?? 'pending') : busy ? 'pending' : 'rejected';
  let lastError: string | null = ensured.ok
    ? null
    : busy
    ? RATE_LIMITED
    : (ensured.detail ?? 'meta_rejected');
  let templateId: string | undefined = ensured.templateId;
  const remote = busy ? null : await provider.getTemplateStatus({
    tenantUserId,
    wabaId: gate.wabaId,
    templateName: spec.name,
    language: spec.language,
  });
  if (remote?.ok && remote.status !== 'unknown' && remote.status !== 'none') {
    status = remote.status;
    templateId = remote.templateId ?? templateId;
    if (status !== 'rejected') lastError = null;
  }
  if (!['pending', 'approved', 'rejected', 'paused', 'disabled'].includes(status)) status = 'pending';
  const now = new Date().toISOString();

  await db.from('tenant_whatsapp_templates').upsert({
    tenant_user_id: tenantUserId,
    provider: gate.providerId,
    template_key: customTextTemplateKey(kind),
    template_name: name,
    language: 'ar',
    category: 'utility',
    status,
    template_id: templateId ?? null,
    last_error: lastError,
    body_text: spec.bodyText,
    updated_at: now,
  }, { onConflict: 'tenant_user_id,provider,template_name,language' });

  const cleanTitle = String(title ?? '').replace(/\s+/g, ' ').trim().slice(0, 40) || null;
  const { data: row, error } = await db.from('wa_custom_texts').insert({
    tenant_user_id: tenantUserId,
    kind,
    title: cleanTitle,
    body_ar: text,
    meta_name: name,
    status,
    last_error: lastError,
    created_at: now,
    updated_at: now,
  }).select('id').single();
  if (error) {
    const limit = String(error.message ?? '').includes('wa_custom_texts_limit');
    return {
      ok: false,
      error: limit ? 'limit' : 'save_failed',
      message_ar: limit
        ? `لديك ${CUSTOM_TEXT_MAX_PER_KIND} قوالب لهذه الرسالة، وهو الحد. احذف قالباً ثم أضف الجديد.`
        : 'تعذّر حفظ القالب.',
    };
  }

  if (status === 'rejected') {
    return {
      ok: false,
      id: String(row.id),
      status,
      error: 'meta_rejected',
      message_ar: 'رفضت ميتا النص. عدّله (بلا ترويج وبكلمات أكثر حول المتغيرات) ثم أرسله من جديد.',
    };
  }
  return {
    ok: true,
    id: String(row.id),
    status,
    message_ar: status === 'approved'
      ? 'وافقت ميتا على القالب. اختره من القائمة ليبدأ الإرسال به.'
      : 'أُرسل القالب لميتا للموافقة (عادة دقائق إلى ساعات). حتى توافق وتختاره يبقى القالب الحالي يُرسل.',
  };
}

/** القالب أوقفه زحام ميتا لا رفضها. */
export function customTextBlockedByRateLimit(
  status: string | null | undefined,
  lastError: string | null | undefined,
): boolean {
  if (status !== 'pending' && status !== 'rejected') return false;
  return lastError === RATE_LIMITED || isMetaRateLimited(lastError);
}

/** يعيد إرسال نص أوقفه زحام ميتا. true إذا تغيرت حالته. */
async function resubmitCustomText(
  db: SupabaseClient,
  // deno-lint-ignore no-explicit-any
  provider: any,
  providerId: string,
  wabaId: string,
  row: Row,
): Promise<boolean> {
  const spec = customTextSpec(row.kind, row.meta_name, row.body_ar);
  const ensured = await provider.ensureTemplate({
    tenantUserId: row.tenant_user_id,
    wabaId,
    templateName: spec.name,
    language: spec.language,
    category: spec.category,
    bodyText: spec.bodyText,
    exampleBodyParams: spec.exampleBodyParams,
  });
  if (!ensured.ok && isMetaRateLimited(ensured.detail)) return false;
  const status = ensured.ok ? (ensured.status ?? 'pending') : 'rejected';
  const lastError = ensured.ok ? null : (ensured.detail ?? 'meta_rejected');
  const now = new Date().toISOString();
  await db
    .from('tenant_whatsapp_templates')
    .update({
      status,
      last_error: lastError,
      template_id: ensured.templateId ?? null,
      updated_at: now,
    })
    .eq('tenant_user_id', row.tenant_user_id)
    .eq('provider', providerId)
    .eq('template_name', row.meta_name);
  await db
    .from('wa_custom_texts')
    .update({ status, last_error: lastError, updated_at: now })
    .eq('id', row.id);
  return true;
}

/** القوائم والاختيارات، بعد سؤال ميتا عن المنتظر منها (بلا أي انتقال). */
export async function customTextStatus(
  supabase: SupabaseClient,
  tenantUserId: string,
): Promise<{ ok: true; texts: Row[]; choices: Choice[]; max_per_kind: number; official: boolean }> {
  const db = writeClient(supabase);
  const gate = await gateFor(db, tenantUserId);
  const provider = gate.official ? getWhatsAppProvider(gate.providerId) : null;
  const read = async () =>
    ((await db
      .from('wa_custom_texts')
      .select('*')
      .eq('tenant_user_id', tenantUserId)
      .order('created_at', { ascending: true })).data ?? []) as Row[];
  let rows = await read();
  let changed = false;
  if (provider && gate.wabaId) {
    for (const row of rows) {
      if (customTextBlockedByRateLimit(row.status, row.last_error)) {
        if (await resubmitCustomText(db, provider, gate.providerId, gate.wabaId, row)) {
          changed = true;
        }
        continue;
      }
      if (row.status !== 'pending' && row.status !== 'paused') continue;
      const remote = await provider.getTemplateStatus({
        tenantUserId,
        wabaId: gate.wabaId,
        templateName: row.meta_name,
        language: 'ar',
      });
      if (!remote.ok || remote.status === 'unknown' || remote.status === 'none') continue;
      if (remote.status === row.status) continue;
      // يحدّث القائمة عبر wa_custom_texts_sync_status، ويُشعر المالك.
      await db
        .from('tenant_whatsapp_templates')
        .update({ status: remote.status, updated_at: new Date().toISOString() })
        .eq('tenant_user_id', tenantUserId)
        .eq('template_name', row.meta_name);
      changed = true;
    }
  }
  if (changed) rows = await read();
  const { data: choices } = await db
    .from('wa_message_choice')
    .select('kind, custom_text_id')
    .eq('tenant_user_id', tenantUserId);
  return {
    ok: true,
    texts: rows,
    choices: (choices ?? []) as Choice[],
    max_per_kind: CUSTOM_TEXT_MAX_PER_KIND,
    official: gate.official,
  };
}

/** المالك يختار قالب الإرسال: id لقالب وافقت عليه ميتا، أو null = الجاهز. */
export async function chooseCustomTextFor(
  supabase: SupabaseClient,
  tenantUserId: string,
  kind: CustomTextKind,
  customTextId: string | null,
): Promise<CustomTextResult> {
  const db = writeClient(supabase);
  if (customTextId == null && kind === 'followup') {
    return {
      ok: false,
      error: 'followup_needs_template',
      message_ar: 'تذكير الغيار يُرسل بأحد قوالبك فقط. اختر قالباً وافقت عليه ميتا.',
    };
  }
  if (customTextId != null) {
    await customTextStatus(supabase, tenantUserId);
    const { data } = await db
      .from('wa_custom_texts')
      .select('status, kind')
      .eq('tenant_user_id', tenantUserId)
      .eq('id', customTextId)
      .maybeSingle();
    if (!data || data.kind !== kind) {
      return { ok: false, error: 'not_found', message_ar: 'القالب غير موجود.' };
    }
    if (data.status !== 'approved') {
      return {
        ok: false,
        status: String(data.status),
        error: 'not_approved',
        message_ar: data.status === 'rejected'
          ? 'رفضت ميتا هذا القالب، فلا يمكن الإرسال به. عدّله وأرسله من جديد.'
          : 'لم توافق ميتا على هذا القالب بعد. يبقى القالب الحالي يُرسل.',
      };
    }
  }
  const { error } = await db.from('wa_message_choice').upsert({
    tenant_user_id: tenantUserId,
    kind,
    custom_text_id: customTextId,
    updated_at: new Date().toISOString(),
  }, { onConflict: 'tenant_user_id,kind' });
  if (error) return { ok: false, error: 'save_failed', message_ar: 'تعذّر الحفظ.' };
  return {
    ok: true,
    message_ar: customTextId ? 'صار الإرسال بهذا القالب من الآن.' : 'صار الإرسال بالرسالة الجاهزة من الآن.',
  };
}

/** يحذف قالباً من القائمة ومن ميتا (يحرر مكاناً). لا يُحذف المستعمل الآن. */
export async function deleteCustomText(
  supabase: SupabaseClient,
  tenantUserId: string,
  customTextId: string,
): Promise<CustomTextResult> {
  const db = writeClient(supabase);
  const { data: row } = await db
    .from('wa_custom_texts')
    .select('*')
    .eq('tenant_user_id', tenantUserId)
    .eq('id', customTextId)
    .maybeSingle();
  if (!row) return { ok: false, error: 'not_found', message_ar: 'القالب غير موجود.' };
  const { data: used } = await db
    .from('wa_message_choice')
    .select('kind')
    .eq('tenant_user_id', tenantUserId)
    .eq('custom_text_id', customTextId)
    .maybeSingle();
  if (used) {
    return {
      ok: false,
      error: 'in_use',
      message_ar: 'هذا القالب يُرسل الآن. اختر غيره أولاً ثم احذفه.',
    };
  }
  const name = String(row.meta_name);
  if (!isLegacyFollowupName(name)) {
    const gate = await gateFor(db, tenantUserId);
    if (gate.official && gate.wabaId) {
      await deleteMetaTemplate(tenantUserId, gate.wabaId, name);
    }
    await db
      .from('tenant_whatsapp_templates')
      .delete()
      .eq('tenant_user_id', tenantUserId)
      .eq('template_name', name);
  }
  await db.from('wa_custom_texts').delete().eq('id', customTextId).eq('tenant_user_id', tenantUserId);
  return { ok: true, message_ar: 'حُذف القالب.' };
}

const GRAPH = `https://graph.facebook.com/${
  Deno.env.get('META_GRAPH_API_VERSION')?.trim() || 'v26.0'
}`;

/** حذف من ميتا بالاسم — أفضل جهد: فشله لا يمنع الحذف من القائمة. */
async function deleteMetaTemplate(tenantUserId: string, wabaId: string, name: string) {
  try {
    const token = await resolveGraphAccessToken({ userId: tenantUserId, wabaId });
    if (!token) return;
    const res = await fetch(
      `${GRAPH}/${encodeURIComponent(wabaId)}/message_templates?name=${encodeURIComponent(name)}`,
      { method: 'DELETE', headers: { Authorization: `Bearer ${token}` } },
    );
    if (!res.ok) console.warn('meta template delete', name, res.status);
  } catch (e) {
    console.warn('meta template delete', name, String(e).slice(0, 120));
  }
}

/**
 * عند الإرسال: القالب الذي اختاره المالك (وما زال موافقاً عليه) ومتغيراته،
 * أو null فيُرسل الجاهز. قالب جديد موافق عليه لا يُستعمل حتى يختاره المالك.
 */
export async function chooseCustomText(
  supabase: SupabaseClient,
  tenantUserId: string,
  _providerId: string,
  kind: CustomTextKind,
  source: Record<string, string>,
): Promise<{ spec: DefaultTemplateSpec; variables: Record<string, string> } | null> {
  try {
    const db = writeClient(supabase);
    const { data: choice } = await db
      .from('wa_message_choice')
      .select('custom_text_id')
      .eq('tenant_user_id', tenantUserId)
      .eq('kind', kind)
      .maybeSingle();
    const id = choice?.custom_text_id ? String(choice.custom_text_id) : null;
    if (!id) return null;
    const { data } = await db
      .from('wa_custom_texts')
      .select('*')
      .eq('tenant_user_id', tenantUserId)
      .eq('id', id)
      .maybeSingle();
    const row = data as Row | null;
    if (!row || row.status !== 'approved') return null;

    if (isLegacyFollowupName(row.meta_name)) {
      const { data: rule } = await db
        .from('wa_oil_followup_rules')
        .select('body_template')
        .eq('tenant_user_id', tenantUserId)
        .maybeSingle();
      const body = String(rule?.body_template ?? '').trim() || row.body_ar;
      return { spec: buildFollowupSpecFromArabic(body, row.meta_name), variables: source };
    }

    const spec = customTextSpec(kind, row.meta_name, row.body_ar);
    const hidden = kind === 'oil_card' ? await loadOilCardHiddenFields(supabase, tenantUserId) : [];
    const values = customTextValues(kind, spec, source, hidden);
    return { spec, variables: { ...source, ...values } };
  } catch (e) {
    console.warn('custom text choice', String(e).slice(0, 160));
    return null;
  }
}
