import { US_VISC_TAG } from './car_spec.ts';
/**
 * ق3/ق4 (docs/specs/assistant_field_learning_plan_ar.md):
 * - ما تضعه المحلات فعلاً (من بطاقاتها) يُذكر بعد الرسمي، ولا يغيّره أبداً.
 * - السيارة العراقية: الوارد، بدل مكينة، بدل كير — يقولها صاحب المحل للمساعد مرة وتُحفظ.
 */
export const MIN_SHOPS = 3;

export type FieldStats = {
  cards?: number;
  shops?: number;
  viscosity?: { v: string; n: number; shops: number }[];
  liters_median?: number | null;
  odo?: { from_km: number; cards: number; shops: number; viscosity: { v: string; n: number; shops: number }[] } | null;
};

const visc = (xs: { v: string; n: number; shops: number }[] = []) =>
  xs.filter((x) => x.shops >= 2).map((x) => `${x.v} (${x.n} مرة في ${x.shops} محلات)`).join('، ');

/** ملخص جاهز للمساعد، أو null إن كانت المحلات أقل من 3 (لا يكفي لقول «أغلب المحلات»). */
export function practiceSummary(s: FieldStats | null | undefined): Record<string, string> | null {
  if (!s || (s.shops ?? 0) < MIN_SHOPS) return null;
  const out: Record<string, string> = {
    shops_practice: `من ${s.cards} بطاقة في ${s.shops} محلات تستعمل نابو`,
  };
  const all = visc(s.viscosity);
  if (all) out.shops_viscosity = all;
  if (s.liters_median) out.shops_liters = `${Math.round(s.liters_median * 10) / 10} لتر غالباً`;
  if (s.odo && s.odo.shops >= MIN_SHOPS) {
    const o = visc(s.odo.viscosity);
    if (o) out.shops_viscosity_this_odo = `لعداد ${s.odo.from_km >= 200000 ? 'فوق 200 ألف' : s.odo.from_km >= 100000 ? '100–200 ألف' : 'أقل من 100 ألف'}: ${o}`;
  }
  const top = (s.viscosity ?? []).find((x) => x.shops >= 2);
  const odoTop = out.shops_viscosity_this_odo ? (s.odo?.viscosity ?? []).find((x) => x.shops >= 2) : undefined;
  if (top) {
    // جملة جاهزة: النموذج يُسقط الأرقام الخام أحياناً، والجملة تُقال كما هي.
    const band = s.odo && s.odo.from_km >= 200000 ? 'فوق 200 ألف' : s.odo && s.odo.from_km >= 100000 ? 'بين 100 و200 ألف' : 'أقل من 100 ألف';
    out.say = `وأغلب المحلات اللي تستعمل نابو تضع لها ${top.v}` +
      (odoTop && odoTop.v !== top.v ? `، وللعداد ${band} أكثرها ${odoTop.v}` : '') + '.';
  }
  return Object.keys(out).length > 1 ? out : null;
}

export const ORIGINS = ['gulf', 'us', 'korea', 'iraq_agency', 'europe', 'china', 'other'] as const;
export type Origin = (typeof ORIGINS)[number];
export const ORIGIN_AR: Record<Origin, string> = {
  gulf: 'وارد خليجي', us: 'وارد أمريكي', korea: 'وارد كوري', iraq_agency: 'وكالة عراقية',
  europe: 'وارد أوروبي', china: 'وارد صيني', other: 'وارد آخر',
};

/**
 * أي دليل يناسب وارد السيارة:
 * - أمريكي + صف من الدليل الأمريكي: اللزوجة صحيحة لسيارته، فيُحذف تنبيه «قد تختلف للخليجي».
 * - أمريكي + صف من دليل الشرق الأوسط: تنبيه أن الأمريكي قد يطلب لزوجة أخف.
 * - خليجي/وكالة + دليل أمريكي: يبقى التنبيه كما هو.
 */
export function applyOrigin(row: Record<string, unknown>, notes: string, origin?: string | null): Record<string, unknown> {
  if (!origin || !(ORIGINS as readonly string[]).includes(origin)) return row;
  const out: Record<string, unknown> = { ...row, origin: ORIGIN_AR[origin as Origin] };
  if (origin === 'us' && notes.startsWith('official:US')) {
    delete out.oil_note;
    if (typeof out.oil === 'string') out.oil = out.oil.replace(` ${US_VISC_TAG}`, '');
    out.origin_note = 'السيارة أمريكية والدليل أمريكي رسمي: اللزوجة والكمية تنطبقان عليها';
  } else if (origin === 'us' && notes.startsWith('official:ME')) {
    out.origin_note = 'هذا دليل الشرق الأوسط والسيارة أمريكية: الأمريكي قد يطلب لزوجة أخف، تأكد من غطاء الزيت';
  }
  return out;
}

/** تخمين الوارد من رقم الشاصي: فكّ كامل من NHTSA + خانة تحقق صحيحة = غالباً أمريكي/كندي. */
export function originGuess(level: string, checkOk: boolean | undefined): string | null {
  return level === 'full' && checkOk === true ? 'غالباً وارد أمريكي/كندي (رقم الشاصي مسجّل في أمريكا). تأكد من صاحب السيارة' : null;
}

/** مفتاح السيارة في ملفها: رقم الشاصي أو اللوحة كما كُتبت، بلا مسافات. */
export function vehicleKey(v: unknown): string | null {
  const k = String(v ?? '').toUpperCase().replace(/[\s-]/g, '').slice(0, 30);
  return k.length >= 3 ? k : null;
}
