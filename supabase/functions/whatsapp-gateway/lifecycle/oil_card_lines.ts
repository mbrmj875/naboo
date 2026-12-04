/**
 * قوالب أسطر بطاقة الغيار — المرحلة 2 من docs/specs/oil_card_whatsapp_shape_plan_ar.md.
 *
 * التطبيق يرسل سطراً لكل ما حدث في الزيارة (`line_car`، `line_oil`…)، وما لم
 * يحدث لا مفتاح له. هنا: نُسقط ما أخفاه المحل من إعداداته، وندمج الأسطر إن
 * زادت على [OIL_CARD_MAX_LINES]، ونختار قالب `oil_card_l{N}_ar` بعدد الأسطر.
 * فلا يظهر في رسالة الزبون سطر فارغ أو شرطة أبداً.
 */

import type { SupabaseClient } from 'https://esm.sh/@supabase/supabase-js@2.49.1';
import { TemplateKey } from '../notifications/notification_request.ts';
import type { DefaultTemplateSpec } from './default_template_registry.ts';
import { sanitizeTemplateParam } from '../providers/template_params.ts';

/** بنفس ترتيب `oilCardLineKeys` في التطبيق و`hidden_fields` في `wa_oil_card_settings`. */
export const OIL_CARD_LINE_KEYS = [
  'car',
  'odometer',
  'oil',
  'hyd_gear',
  'hyd_power',
  'filters',
  'products',
  'services',
  'discount',
  'payment',
  'employee',
  'notes',
] as const;

export const OIL_CARD_LINE_PARAM_PREFIX = 'line_';
export const OIL_CARD_MAX_LINES = 8;
export const OIL_CARD_LINES_TEMPLATE_KEY = TemplateKey.oilCardLines;

/** ما يُدمج أولاً حين تزيد الأسطر — الأقل أهمية للزبون أولاً. */
const MERGE_ORDER: Array<[string, string]> = [
  ['hyd_gear', 'hyd_power'],
  ['employee', 'notes'],
  ['discount', 'payment'],
  ['products', 'services'],
  ['car', 'odometer'],
];

/** ميتا تحد نص القالب بعد التعبئة بـ 1024 حرفاً (خطأ 132005). */
const HYDRATED_LIMIT = 1024;
const SAFETY_MARGIN = 24;

const RATING_ASK = '⭐ تقييمكم يهمّنا:\n' +
  'ردّوا برقم من *1 إلى 10* لجودة العمل (مثال: 9)\n' +
  'أو اكتبوا ملاحظة قصيرة عن الخدمة — ردّكم يصل مباشرة للمحل 💬';

const EXAMPLE_LINES = [
  '🚗 *السيارة:* تويوتا كامري · 2018 · لوحة 12345',
  '🔢 *العداد:* 120500 كم · *الغيار القادم:* 125500 كم',
  '🛢️ *الزيت:* توتال · 10W40 · 4 لتر',
  '🔧 *الفلتر:* فلتر زيت تويوتا أصلي',
  '🛒 *المنتجات:* منظف بخاخ ×1',
  '📋 *الخدمات:* غسل محرك',
  '💰 *الإجمالي:* 42,000 د.ع · *المدفوع:* 42,000 د.ع · مدفوع بالكامل ✅',
  '👨‍🔧 *الفني:* علي',
];

export function oilCardLineTemplateName(count: number): string {
  return `oil_card_l${count}_ar`;
}

function bodyFor(count: number): string {
  const slots = Array.from({ length: count }, (_, i) => `{{${i + 3}}}`);
  return 'مرحباً {{1}}،\n' +
    'شكراً لزيارتكم *{{2}}* 🙏\n\n' +
    'تفاصيل الزيارة:\n' +
    slots.join('\n') + '\n\n' +
    'نراكم عند موعد الصيانة القادمة ✨\n\n' +
    RATING_ASK;
}

/** مفتاح معامل السطر i (من 1) داخل متغيرات الإرسال. */
export function oilCardSlotKey(i: number): string {
  return `__oil_line_${i}`;
}

export function oilCardLineTemplate(count: number): DefaultTemplateSpec {
  return {
    key: TemplateKey.oilCardLines,
    name: oilCardLineTemplateName(count),
    language: 'ar',
    category: 'utility',
    bodyText: bodyFor(count),
    paramKeys: [
      'customer',
      'shop',
      ...Array.from({ length: count }, (_, i) => oilCardSlotKey(i + 1)),
    ],
    exampleBodyParams: [
      'أحمد',
      'مركز البصرة لتبديل الزيوت',
      ...EXAMPLE_LINES.slice(0, count),
    ],
  };
}

export const oilCardLineTemplates: DefaultTemplateSpec[] = Array.from(
  { length: OIL_CARD_MAX_LINES },
  (_, i) => oilCardLineTemplate(i + 1),
);

/** هل أرسل التطبيق أسطراً؟ (التطبيق القديم لا يرسلها فيبقى على قالبه.) */
export function hasOilCardLines(variables: Record<string, string>): boolean {
  return Object.keys(variables).some((k) => k.startsWith(OIL_CARD_LINE_PARAM_PREFIX));
}

/**
 * الأسطر النهائية بالترتيب: بلا المخفي، مدموجة حتى [OIL_CARD_MAX_LINES]،
 * ومقصوصة لتبقى الرسالة كلها تحت حد ميتا.
 */
export function buildOilCardLines(
  variables: Record<string, string>,
  hiddenFields: Iterable<string> = [],
): string[] {
  const hidden = new Set(hiddenFields);
  const entries: Array<{ keys: string[]; text: string }> = [];
  for (const key of OIL_CARD_LINE_KEYS) {
    if (hidden.has(key)) continue;
    const raw = String(variables[`${OIL_CARD_LINE_PARAM_PREFIX}${key}`] ?? '').trim();
    if (!raw || raw === '-') continue;
    entries.push({ keys: [key], text: sanitizeTemplateParam(raw) });
  }

  for (const [a, b] of MERGE_ORDER) {
    if (entries.length <= OIL_CARD_MAX_LINES) break;
    const ia = entries.findIndex((e) => e.keys.includes(a));
    const ib = entries.findIndex((e) => e.keys.includes(b));
    if (ia < 0 || ib < 0 || ia === ib) continue;
    const [first, second] = ia < ib ? [ia, ib] : [ib, ia];
    entries[first] = {
      keys: [...entries[first].keys, ...entries[second].keys],
      text: `${entries[first].text} — ${entries[second].text}`,
    };
    entries.splice(second, 1);
  }
  // احتياط لو بقيت أكثر (مفاتيح كلها حاضرة ولم تكفِ الأزواج): يُدمج الأخير بما قبله.
  while (entries.length > OIL_CARD_MAX_LINES) {
    const last = entries.pop()!;
    const prev = entries[entries.length - 1];
    prev.text = `${prev.text} — ${last.text}`;
  }

  return entries.map((e) => e.text);
}

/**
 * يقص أطول سطر حتى تتسع الرسالة كاملة (نص القالب + الاسم + المحل + الأسطر) لحد ميتا.
 */
export function fitOilCardLines(
  lines: string[],
  customer: string,
  shop: string,
): string[] {
  if (lines.length === 0) return lines;
  const staticLen = bodyFor(lines.length).replace(/\{\{\d+\}\}/g, '').length;
  const budget = HYDRATED_LIMIT - SAFETY_MARGIN - staticLen - customer.length -
    shop.length;
  const out = [...lines];
  let total = out.reduce((n, l) => n + l.length, 0);
  while (total > budget) {
    let idx = 0;
    for (let i = 1; i < out.length; i++) {
      if (out[i].length > out[idx].length) idx = i;
    }
    const over = total - budget;
    const keep = Math.max(12, out[idx].length - over - 1);
    if (keep >= out[idx].length) break;
    out[idx] = `${out[idx].slice(0, keep)}…`;
    total = out.reduce((n, l) => n + l.length, 0);
  }
  return out;
}

/** الأسطر التي أخفاها المحل دائماً من شاشة «شكل بطاقة واتساب». */
export async function loadOilCardHiddenFields(
  supabase: SupabaseClient,
  tenantUserId: string,
): Promise<string[]> {
  const { data } = await supabase
    .from('wa_oil_card_settings')
    .select('hidden_fields')
    .eq('tenant_user_id', tenantUserId)
    .maybeSingle();
  const raw = data?.hidden_fields;
  return Array.isArray(raw) ? raw.map((v) => String(v)) : [];
}

/** أسماء قوالب الأسطر المعتمدة لهذا المحل على مزوده الحالي. */
export async function loadApprovedOilCardLineTemplates(
  supabase: SupabaseClient,
  tenantUserId: string,
  provider: string,
): Promise<Set<string>> {
  const { data } = await supabase
    .from('tenant_whatsapp_templates')
    .select('template_name, status')
    .eq('tenant_user_id', tenantUserId)
    .eq('provider', provider)
    .eq('template_key', TemplateKey.oilCardLines)
    .eq('status', 'approved');
  return new Set((data ?? []).map((r) => String(r.template_name)));
}
