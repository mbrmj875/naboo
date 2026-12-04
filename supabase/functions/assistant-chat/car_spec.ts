/**
 * خبير السيارات (4.9، م1-13، م1-14): الدليل المشترك أولاً، والبحث عند الغياب.
 *
 * - الطلب الفرعي معزول: لا يحمل إلا الصنع والموديل والسنة والمحرك.
 * - الثقة تُحسب من المصادر بعد وصولها، لأن أداة البحث لا تقبل حصر النطاقات.
 * - verified وsingle_source تُحفظان. unverified لا تُحفظ ولا تُعرض أرقامها.
 */
import type { SupabaseClient } from 'https://esm.sh/@supabase/supabase-js@2.49.1';
import { chat, type ChatResult, type Usage, type WebSource, ZERO_USAGE } from '../_shared/llm.ts';

export type CarQuery = { make: string; model: string; year?: number; engine?: string; fuel?: string; nickname?: string };

export type CarFacts = {
  capacity_l?: number;
  viscosity_primary?: string;
  viscosity_alt?: string;
  oil_spec?: string;
  filter_refs?: string[];
  interval_km?: number;
  year_from?: number;
  year_to?: number;
  fluids?: Fluids;
  per_source?: { url: string; capacity_l?: number; viscosity?: string; official?: boolean }[];
};

/** سوائل غير زيت المحرك (ش2). كل واحد اختياري: ما لم يجده البحث يبقى فارغاً. */
export type Fluid = { type: string; capacity_l?: number; color?: string };
export type Fluids = Partial<Record<'atf' | 'manual_gear' | 'brake' | 'coolant' | 'power_steering' | 'differential', Fluid>>;
export const FLUID_KEYS = ['atf', 'manual_gear', 'brake', 'coolant', 'power_steering', 'differential'] as const;

export type Confidence = 'verified' | 'single_source' | 'unverified';

/** الصانع → كلمات نطاقه الرسمي (دليل المالك على موقع الشركة يكفي وحده). */
const MAKER_DOMAINS: Record<string, string[]> = {
  toyota: ['toyota'], lexus: ['lexus', 'toyota'], hyundai: ['hyundai', 'hyundaiusa'], kia: ['kia', 'kiausa'], nissan: ['nissan', 'nissanusa', 'infiniti'],
  honda: ['honda'], mitsubishi: ['mitsubishi'], chevrolet: ['chevrolet', 'gm.com'], gmc: ['gmc', 'gm.com'],
  ford: ['ford'], mazda: ['mazda'], suzuki: ['suzuki'], volkswagen: ['volkswagen', 'vw.com'], bmw: ['bmw'],
  mercedes: ['mercedes'], chery: ['chery'], geely: ['geely'], changan: ['changan'], peugeot: ['peugeot'],
  renault: ['renault'], dodge: ['dodge', 'mopar'], jeep: ['jeep', 'mopar'], isuzu: ['isuzu'], subaru: ['subaru'],
  chrysler: ['chrysler', 'mopar'], ram: ['ramtrucks', 'mopar'], cadillac: ['cadillac', 'gm.com'], buick: ['buick', 'gm.com'],
  lincoln: ['lincoln', 'ford'], genesis: ['genesis', 'hyundai'], infiniti: ['infiniti', 'nissan'], haval: ['haval', 'gwm'],
  mg: ['mgmotor'], 'land rover': ['landrover'],
};

/** أسماء عربية شائعة للصانع. الأسماء الدارجة للموديلات في جدول assistant_car_aliases. */
const MAKE_AR: Record<string, string> = {
  'تويوتا': 'toyota', 'لكزس': 'lexus', 'هيونداي': 'hyundai', 'هونداي': 'hyundai', 'كيا': 'kia', 'نيسان': 'nissan',
  'هوندا': 'honda', 'متسوبيشي': 'mitsubishi', 'ميتسوبيشي': 'mitsubishi', 'شفرليت': 'chevrolet', 'شيفروليه': 'chevrolet',
  'شوفرليت': 'chevrolet', 'جمس': 'gmc', 'فورد': 'ford', 'مازدا': 'mazda', 'سوزوكي': 'suzuki', 'فولكس': 'volkswagen',
  'بي ام': 'bmw', 'مرسيدس': 'mercedes', 'شيري': 'chery', 'جيلي': 'geely', 'شانجان': 'changan', 'بيجو': 'peugeot',
  'رينو': 'renault', 'دوج': 'dodge', 'جيب': 'jeep', 'ايسوزو': 'isuzu', 'سوبارو': 'subaru',
  // كانت «كرايسلر» تُحفظ صانعاً آخر فتكررت كرايسلر 300 بقيمتين (دراسة 2026-12-01).
  'كرايسلر': 'chrysler', 'كرايزلر': 'chrysler', 'رام': 'ram', 'كاديلاك': 'cadillac', 'بيوك': 'buick', 'لينكولن': 'lincoln',
  'جينيسيس': 'genesis', 'جنسس': 'genesis', 'انفنتي': 'infiniti', 'انفينيتي': 'infiniti', 'هافال': 'haval', 'ام جي': 'mg',
  'لاند روفر': 'land rover', 'رنج': 'land rover', 'شيفروليت': 'chevrolet', 'شفروليه': 'chevrolet', 'لكسز': 'lexus',
  'mercedes benz': 'mercedes', 'chevy': 'chevrolet', 'vw': 'volkswagen',
};

/** حجم المحرك كمفتاح ثابت («2.5L 4cyl» و«2500cc» → «2.5»). بلا حجم = null. */
export function normEngine(e?: string | null): string | null {
  if (!e) return null;
  const d = /(\d)[.,](\d)/.exec(e);
  if (d) return `${d[1]}.${d[2]}`;
  const cc = /(\d{3,4})\s*(cc|سي)/i.exec(e);
  if (cc) return (Number(cc[1]) / 1000).toFixed(1);
  return null;
}

export function norm(s: string): string {
  return s.trim().toLowerCase()
    .replace(/[أإآ]/g, 'ا').replace(/ة/g, 'ه').replace(/ى/g, 'ي')
    .replace(/[^a-z0-9ء-ي]+/g, ' ').trim();
}

export function normMake(make: string): string {
  const n = norm(make);
  return MAKE_AR[n] ?? n;
}

export function domainOf(url: string): string {
  try {
    return new URL(url).hostname.replace(/^www\./, '');
  } catch {
    return '';
  }
}

/** الجذر المسجَّل للنطاق (toyota.com و parts.toyota.com نطاق واحد). */
function rootOf(host: string): string {
  const p = host.split('.');
  return p.length <= 2 ? host : p.slice(-2).join('.');
}

export function isOfficial(url: string, make: string): boolean {
  const host = domainOf(url);
  // جزء كامل من النطاق (toyota.ca، assets.sia.toyota.com، ownersmanual.kia.com)، لا مقطع داخل اسم
  // موقع آخر (toyotanation.com منتدى وليس الشركة).
  const labels = host.split('.');
  return (MAKER_DOMAINS[normMake(make)] ?? [normMake(make)]).some((k) =>
    k.length >= 2 && (k.includes('.') ? host === k || host.endsWith(`.${k}`) : labels.includes(k)));
}

const VISC = /(\d{1,2})\s*w\s*-?\s*(\d{2})/i;
export function normViscosity(v?: string): string | undefined {
  const m = v ? VISC.exec(v) : null;
  return m ? `${Number(m[1])}W-${Number(m[2])}` : undefined;
}

/**
 * درجة الثقة: verified فقط من مصدر الشركة المصنعة (دليل المالك الرسمي). اتفاق
 * موقعين غير رسميين = single_source (طلب صاحب المشروع 2026-12-02: الموثّق من الكتالوج الرسمي فقط).
 * تعارض أو لا مصدر = unverified.
 */
export function grade(f: CarFacts, sources: WebSource[], make: string): Confidence {
  if (f.capacity_l == null || !normViscosity(f.viscosity_primary)) return 'unverified';
  const per = (f.per_source ?? []).filter((p) => /^https?:\/\//.test(p.url));
  const v = normViscosity(f.viscosity_primary);
  const agree = per.filter((p) =>
    p.capacity_l != null && Math.abs(p.capacity_l - f.capacity_l!) <= 0.2 &&
    (!p.viscosity || normViscosity(p.viscosity) === v)
  );
  const conflict = per.some((p) =>
    (p.capacity_l != null && Math.abs(p.capacity_l - f.capacity_l!) > 0.2) ||
    (p.viscosity && normViscosity(p.viscosity) && normViscosity(p.viscosity) !== v)
  );
  if (agree.some((p) => isOfficial(p.url, make))) return 'verified';
  const roots = new Set(agree.map((p) => rootOf(domainOf(p.url))).filter(Boolean));
  if (conflict) {
    // أغلبية واضحة من مواقع مختلفة رغم مخالف (مثلاً محرك أوروبي بنفس الاسم):
    // تُعرض بتنبيه وتذهب لمراجعة صاحب المشروع، ولا تُوثَّق تلقائياً.
    const against = new Set(
      per.filter((p) => !agree.includes(p) && (p.capacity_l != null || p.viscosity))
        .map((p) => rootOf(domainOf(p.url))).filter(Boolean),
    );
    return roots.size >= 2 && roots.size > against.size ? 'single_source' : 'unverified';
  }
  if (agree.length >= 1 || sources.length >= 1) return 'single_source';
  return 'unverified';
}

/** يقرأ أول كائن JSON من النص. */
export function parseFacts(text: string): CarFacts | null {
  const a = text.indexOf('{');
  const b = text.lastIndexOf('}');
  if (a < 0 || b <= a) return null;
  try {
    const o = JSON.parse(text.slice(a, b + 1)) as Record<string, unknown>;
    const num = (x: unknown) => (typeof x === 'number' && isFinite(x) ? x : typeof x === 'string' && x.trim() !== '' && isFinite(Number(x)) ? Number(x) : undefined);
    const str = (x: unknown, max = 40) => (typeof x === 'string' && x.trim() ? x.trim().slice(0, max) : undefined);
    const per = Array.isArray(o.per_source) ? o.per_source : [];
    return {
      capacity_l: num(o.capacity_l),
      viscosity_primary: normViscosity(str(o.viscosity_primary)),
      viscosity_alt: normViscosity(str(o.viscosity_alt)),
      oil_spec: str(o.oil_spec, 80),
      filter_refs: Array.isArray(o.filter_refs) ? o.filter_refs.map(String).map((s) => s.trim().slice(0, 30)).filter(Boolean).slice(0, 6) : [],
      interval_km: num(o.interval_km),
      year_from: num(o.year_from),
      year_to: num(o.year_to),
      fluids: parseFluids(o.fluids, num, str),
      per_source: per.filter((p): p is Record<string, unknown> => !!p && typeof p === 'object').map((p) => ({
        url: String(p.url ?? ''),
        capacity_l: num(p.capacity_l),
        viscosity: str(p.viscosity),
        official: p.official === true,
      })).slice(0, 8),
    };
  } catch {
    return null;
  }
}

function parseFluids(
  v: unknown,
  num: (x: unknown) => number | undefined,
  str: (x: unknown, max?: number) => string | undefined,
): Fluids | undefined {
  if (!v || typeof v !== 'object') return undefined;
  const o = v as Record<string, unknown>;
  const out: Fluids = {};
  for (const k of FLUID_KEYS) {
    const f = o[k];
    if (!f || typeof f !== 'object') continue;
    const x = f as Record<string, unknown>;
    const type = str(x.type, 60);
    if (!type) continue;
    const cap = num(x.capacity_l);
    out[k] = { type, ...(cap && cap > 0 && cap < 30 ? { capacity_l: cap } : {}), ...(str(x.color, 20) ? { color: str(x.color, 20) } : {}) };
  }
  return Object.keys(out).length ? out : undefined;
}

const SEARCH_PROMPT = `ابحث في الإنترنت عن مواصفات زيت المحرك لهذه السيارة، وأجب بكائن JSON واحد فقط بلا شرح:
{"capacity_l": سعة الزيت مع الفلتر باللتر, "viscosity_primary": "اللزوجة الموصى بها", "viscosity_alt": "بديل مقبول أو null",
 "oil_spec": "المواصفة API/ACEA/ILSAC", "filter_refs": ["رقم فلتر الزيت الأصلي"], "interval_km": فترة الغيار بالكيلومتر,
 "year_from": أول سنة تنطبق عليها, "year_to": آخر سنة,
 "fluids": {"atf": {"type": "زيت القير الأوتوماتيك (مثل ATF WS)", "capacity_l": كمية التبديل العادي (تفريغ وتعبئة) لا السعة الكلية}, "manual_gear": {"type": "زيت القير اليدوي", "capacity_l": ...} أو null,
  "brake": {"type": "DOT 3 أو DOT 4"}, "coolant": {"type": "نوع ماء الراديتر", "color": "لونه بالعربي (أحمر، وردي، أخضر، أزرق، برتقالي)", "capacity_l": ...},
  "power_steering": {"type": "زيت الهيدروليك (الباور)، أو «كهربائي بلا زيت»"}, "differential": {"type": "زيت الدبل", "capacity_l": ...} أو null},
 "per_source": [{"url": "رابط المصدر", "capacity_l": السعة فيه, "viscosity": "اللزوجة فيه", "official": true إن كان موقع الشركة أو دليل المالك}]}
اكتب في per_source كل مصدر قرأته بما قاله هو، حتى لو اختلف. لا تخمّن: الحقل المجهول null.`;

/** آخر بحث، لعملية البذرة فقط (المحل النموذجي) لتشخيص الفشل. */
export let lastSearchDebug: Record<string, unknown> | null = null;

export type LookupDeps = {
  admin: SupabaseClient;
  search?: (q: CarQuery) => Promise<ChatResult>;
  /** مهلة البحث؛ البذرة تعطي وقتاً أطول. */
  timeoutMs?: number;
  /** لا يعيد البحث لصف موثّق ينقصه السوائل (الاختبارات). */
  noRefresh?: boolean;
};

/**
 * طلب البحث الفرعي. مقيس 2026-11-24: التفكير وخطوات البحث تستهلك 900 رمز
 * قبل الجواب فيرجع فارغاً («length»)، فالحد 4000. المهلة 25 ثانية في المحادثة،
 * وأطول في البذرة.
 */
async function webSearch(q: CarQuery, timeoutMs = 30_000): Promise<ChatResult> {
  const car = [q.make, q.model, q.year, q.engine, q.fuel].filter(Boolean).join(' ');
  return chat({
    messages: [{ role: 'system', content: SEARCH_PROMPT }, { role: 'user', content: car }],
    tools: [{ type: 'deepseek_web_search' }],
    effort: 'low',
    maxTokens: 5000,
  }, timeoutMs);
}

const FILTER_PROMPT = `ابحث في الإنترنت عن رقم فلتر زيت المحرك لهذه السيارة: الرقم الأصلي للشركة المصنعة (OEM) وأشهر المقابلات.
أجب بكائن JSON واحد فقط بلا شرح:
{"per_source": [{"url": "رابط المصدر", "refs": ["كل رقم فلتر مذكور فيه لهذا المحرك"]}]}
اكتب الأرقام كما هي في الصفحة. لا تخمّن: إن لم تجد رقماً في مصدر فلا تكتبه.`;

/** أرقام فلتر الزيت: رقم ظهر في صفحة لها رابط فقط، والأكثر تكراراً أولاً (حد 6). */
export function pickFilterRefs(text: string): { refs: string[]; urls: string[] } {
  const a = text.indexOf('{');
  const b = text.lastIndexOf('}');
  if (a < 0 || b <= a) return { refs: [], urls: [] };
  let per: unknown[] = [];
  try {
    const o = JSON.parse(text.slice(a, b + 1)) as Record<string, unknown>;
    per = Array.isArray(o.per_source) ? o.per_source : [];
  } catch {
    return { refs: [], urls: [] };
  }
  const count = new Map<string, { ref: string; n: number }>();
  const urls: string[] = [];
  for (const p of per) {
    if (!p || typeof p !== 'object') continue;
    const x = p as Record<string, unknown>;
    const url = String(x.url ?? '');
    if (!/^https?:\/\//.test(url) || !Array.isArray(x.refs)) continue;
    let used = false;
    for (const r of x.refs) {
      const ref = String(r).trim().slice(0, 30);
      // رقم قطعة حقيقي فيه رقم، وليس جملة.
      if (!/\d/.test(ref) || ref.split(/\s+/).length > 3) continue;
      // رقم مجرد قصير («12811») لا يُعرف لأي ماركة؛ الأصلي الرقمي طويل (9091510001).
      if (/^\d+$/.test(ref) && ref.length < 8) continue;
      const key = ref.toUpperCase().replace(/[\s-]/g, '');
      const c = count.get(key) ?? { ref, n: 0 };
      c.n++;
      count.set(key, c);
      used = true;
    }
    if (used) urls.push(url);
  }
  // رقم ورد في مصدر واحد فقط قد يكون خطأ قراءة أو تخميناً: يُقبل ما اتفق عليه مصدران أو أكثر.
  const agreed = [...count.values()].filter((c) => c.n >= 2).sort((x, y) => y.n - x.n).map((c) => c.ref).slice(0, 6);
  return { refs: agreed, urls: agreed.length ? urls.slice(0, 4) : [] };
}

/** بحث رقم فلتر الزيت وحده (لصف رسمي لا يذكر دليله الفلتر). */
export async function searchFilterRefs(q: CarQuery, timeoutMs = 55_000): Promise<{ refs: string[]; urls: string[]; usage: Usage }> {
  const car = [q.make, q.model, q.year, q.engine].filter(Boolean).join(' ');
  const r = await chat({
    messages: [{ role: 'system', content: FILTER_PROMPT }, { role: 'user', content: car }],
    tools: [{ type: 'deepseek_web_search' }],
    effort: 'low',
    maxTokens: 3000,
  }, timeoutMs);
  return { ...pickFilterRefs(r.text), usage: r.usage };
}

type SpecRow = Record<string, unknown>;

function toRow(r: SpecRow, make: string, model: string): Record<string, unknown> {
  const years = r.year_from === r.year_to ? `${r.year_from}` : `${r.year_from}–${r.year_to}`;
  const off = officialNote(r.notes);
  if (!(Array.isArray(r.oil_filter_refs) && r.oil_filter_refs.length)) delete off.filter_note;
  return {
    model: `${make} ${model} ${years}`.trim(),
    capacity_l: r.oil_capacity_l == null ? undefined : Number(r.oil_capacity_l),
    // الوسم داخل اللزوجة نفسها: النموذج كان يُسقط oil_note أحياناً (جارجر 2026-12-02).
    oil: r.viscosity_primary
      ? String(r.notes ?? '').startsWith('official:US') ? `${r.viscosity_primary} ${US_VISC_TAG}` : r.viscosity_primary
      : undefined,
    oil_alt: allowedAlt(r),
    spec: r.oil_spec ?? undefined,
    // رقم واحد للفلتر (نقاش Instinct 2026-12-02): أربعة أرقام تربك العامل.
    filter: Array.isArray(r.oil_filter_refs) && r.oil_filter_refs.length ? String(r.oil_filter_refs[0]) : undefined,
    // فترة من مواقع الزيوت (15 ألف) لا تصلح لحر العراق؛ بلا دليل رسمي نعطي فترة الاستعمال القاسي التقديرية.
    // الدليل الأمريكي فترته بالأميال لطرق أمريكا (8000 كم)، لا تصلح للعراق: نعطي التقدير العراقي.
    ...(off.source && !String(r.notes ?? '').startsWith('official:US') && (r.interval_km || intervalNote(r.notes).interval_note)
      ? { interval_km: r.interval_km ?? undefined, ...intervalNote(r.notes) }
      : { interval_note: IRAQ_INTERVAL_GUESS }),
    engine: r.engine ?? undefined,
    // بلا دليل رسمي: نوع السائل فقط بلا كمية، فالكمية من مواقع غير رسمية تُقال بثقة كاذبة.
    ...fluidCols(r.fluids as Fluids | null | undefined, !off.source),
    ...(off.source ? off : UNOFFICIAL_NOTES),
    confidence: r.confidence,
    sources: r.sources ?? [],
  };
}

/**
 * مصدر الصف إن كان من دليل المالك الرسمي (tool/car_research/official_specs.py).
 * official:ME = دليل الشرق الأوسط. official:US = دليل أمريكي/كندي: الكميات وأنواع السوائل
 * مؤكدة، واللزوجة أمريكية وقد تختلف للخليجي (قرار صاحب المشروع 2026-12-02).
 */
export function officialNote(notes: unknown): Record<string, string> {
  const n = String(notes ?? '');
  // دليل المالك لا يذكر رقم الفلتر؛ رقمه من مواقع القطع.
  const filter_note = 'رقم الفلتر من مواقع القطع لا من الدليل الرسمي';
  if (n.startsWith('official:ME')) return { source: 'دليل المالك الرسمي (الشرق الأوسط)', filter_note };
  // دليل رسمي لسوق غير خليجي يذكر العراق في جدول الزيوت (مثل ألميرا N17 من موقع نيسان جنوب أفريقيا).
  if (n.startsWith('official:INTL')) {
    return {
      source: 'دليل نيسان الرسمي لسوق غير خليجي (موقع نيسان جنوب أفريقيا)، وجدول الزيوت فيه يذكر العراق',
      filter_note,
    };
  }
  if (n.startsWith('official:US')) {
    return {
      source: 'دليل المالك الرسمي الأمريكي',
      filter_note,
      oil_note: 'الكميات من الدليل الرسمي. اللزوجة حسب الدليل الأمريكي، وقد تختلف للسيارة الخليجية',
    };
  }
  return {};
}

/** يُلصق باللزوجة في صف الدليل الأمريكي. */
export const US_VISC_TAG = '(حسب الدليل الأمريكي، قد تختلف للخليجي)';

/** بلا دليل رسمي: فترة الاستعمال القاسي (حر وغبار) كما في أدلة الشرق الأوسط الرسمية (5000–7500 كم). */
export const IRAQ_INTERVAL_GUESS = 'تقديري للعراق (حر وغبار): كل 5000 إلى 7500 كم، لأن الدليل لا يذكر فترة';

/** كل اللزوجات البديلة: العمود يحمل واحدة، والبقية في notes («لزوجات مسموحة أيضاً في الدليل: 5W-30, 10W-30»). */
export function allowedAlt(r: SpecRow): string | undefined {
  const more = /لزوجات مسموحة أيضاً في الدليل: ([^|]+)/.exec(String(r.notes ?? ''))?.[1] ?? '';
  const all = [String(r.viscosity_alt ?? ''), ...more.split(/[,،]/)].map((x) => normViscosity(x)).filter((x): x is string => !!x);
  const uniq = [...new Set(all)].filter((x) => x !== normViscosity(String(r.viscosity_primary ?? '')));
  return uniq.length ? uniq.join('، ') : undefined;
}

/** فرق كبير بين الدليل والمحلات (0.7 لتر فأكثر): غالباً محرك مختلف عن محرك الدليل. */
export function capacityGap(official: unknown, shops: unknown): string | undefined {
  const a = Number(official), b = Number(shops);
  if (!(a > 0 && b > 0) || Math.abs(a - b) < 0.7) return undefined;
  return `فرق كبير: الدليل ${a} لتر والمحلات ${Math.round(b * 10) / 10} لتر. قد يكون المحرك غير محرك الدليل، فتأكد من المحرك قبل الصب واملأ لحد علامة العصا`;
}

/** مدى السعة للصف غير الرسمي: من رقم المصدر ورقم المحلات. */
export function capacityRange(row: Record<string, unknown>, shopsLiters?: number | null): string | undefined {
  if (row.source || row.capacity_l == null) return undefined;
  const a = Number(row.capacity_l);
  const b = shopsLiters ? Math.round(Number(shopsLiters) * 10) / 10 : a;
  const lo = Math.min(a, b), hi = Math.max(a, b);
  const txt = hi - lo >= 0.15 ? `${lo.toFixed(1)}–${hi.toFixed(1)} لتر` : `حوالي ${lo.toFixed(1)} لتر`;
  return `${txt} (غير مؤكد)، املأ لحد علامة العصا`;
}

/** وسوم الصف غير الرسمي (نقاش Instinct 2026-12-02): كل سطر يقول مصدره. */
export const UNOFFICIAL_NOTES: Record<string, string> = {
  oil_note: 'اللزوجة الشائعة لا الرسمية: غير مؤكد، تأكد من غطاء الزيت',
  filter_note: 'رقم شائع من مواقع القطع، تحقق من الفلتر القديم',
  fluids_note: 'أنواع السوائل غير مؤكدة وبلا كمية: املأ لحد العلامة',
};

/** الدليل الرسمي يذكر فترتين: العراق حر وغبار، فالمحفوظة هي فترة الاستعمال القاسي. */
export function intervalNote(notes: unknown): Record<string, string> {
  const m = /الفترة العادية (\d+) كم، والقاسية \(حر وغبار\) (\d+) كم/.exec(String(notes ?? ''));
  return m ? { interval_note: `رسمي من الدليل: كل ${m[1]} كم بالاستعمال العادي، وكل ${m[2]} كم بالاستعمال القاسي (طرق ترابية أو غبار أو حر شديد أو مشاوير قصيرة). اذكر الاثنين ولا تختر عن العامل` } : {};
}

const FLUID_LABEL: Record<(typeof FLUID_KEYS)[number], string> = {
  atf: 'gear_oil', manual_gear: 'manual_gear_oil', brake: 'brake_fluid', coolant: 'coolant',
  power_steering: 'power_steering', differential: 'differential_oil',
};

/** كل سائل نصاً واحداً جاهزاً للعرض: «ATF WS — 3.5 لتر». */
export function fluidCols(f?: Fluids | null, typeOnly = false): Record<string, string> {
  const out: Record<string, string> = {};
  if (!f) return out;
  for (const k of FLUID_KEYS) {
    const x = f[k];
    if (!x?.type) continue;
    out[FLUID_LABEL[k]] = [x.type, x.color, x.capacity_l && !typeOnly ? `${x.capacity_l} لتر` : null].filter(Boolean).join(' — ');
  }
  return out;
}

/** نتيجة بصيغة الهاتف (AssistantToolResult.fromStore) + الكلفة. */
export async function carSpec(q: CarQuery, deps: LookupDeps): Promise<{ result: Record<string, unknown>; usage: Usage; usedWeb: boolean }> {
  const make = normMake(q.make ?? '');
  let model = norm(q.model ?? '');
  if (!make || !model) return { result: { ok: false, tool: 'car_spec', error: 'bad_args:missing_model' }, usage: ZERO_USAGE, usedWeb: false };

  // الاسم الدارج («كامري الكبيرة»، «النترا الشبح») من جدول صاحب المشروع.
  // اسم الجيل («شاص»، «سفاري») يحدد السنوات أيضاً، فيُجرَّب أولاً.
  let mk = make;
  let aliasYears: [number, number] | null = null;
  const keys = [q.nickname ? norm(q.nickname) : '', norm(`${q.make} ${q.model}`), model].filter(Boolean);
  for (const key of keys) {
    const alias = await deps.admin.from('assistant_car_aliases').select('make, model, year_from, year_to, status')
      .eq('alias_norm', key).maybeSingle();
    if (alias.data && alias.data.status !== 'review') {
      mk = String(alias.data.make);
      model = String(alias.data.model);
      if (alias.data.year_from && alias.data.year_to) aliasYears = [Number(alias.data.year_from), Number(alias.data.year_to)];
      break;
    }
  }
  let year = q.year && q.year > 1970 && q.year < 2100 ? Math.round(q.year) : null;
  if (aliasYears && (!year || year < aliasYears[0] || year > aliasYears[1])) year = Math.round((aliasYears[0] + aliasYears[1]) / 2);
  const engine = normEngine(q.engine);

  // المحرك جزء من المفتاح: نفس الموديل بمحركين له سعتان (كرايسلر 300: 3.6 و5.7).
  let sel = deps.admin.from('assistant_car_specs').select('*').eq('make', mk).eq('model', model);
  if (year) sel = sel.lte('year_from', year).gte('year_to', year);
  if (engine) sel = sel.eq('engine', engine);
  const found = await sel.order('hits', { ascending: false }).limit(5);
  let rowsFound = (found.data ?? []) as SpecRow[];
  // المحلات تكتب سعة قريبة خطأً (صني 2020+ «1.5» ومحركها الرسمي 1.6 HR16DE): نأخذ الصف الرسمي الوحيد لتلك السنة.
  let engineMismatch: string | undefined;
  if (engine && !rowsFound.length && year) {
    const alt = await deps.admin.from('assistant_car_specs').select('*').eq('make', mk).eq('model', model)
      .lte('year_from', year).gte('year_to', year).like('notes', 'official:%').limit(3);
    const offRows = (alt.data ?? []) as SpecRow[];
    const near = offRows.length === 1 && Math.abs(Number(offRows[0].engine) - Number(engine)) <= 0.15 ? offRows[0] : undefined;
    if (near) {
      rowsFound = [near];
      engineMismatch = `كُتب المحرك ${engine} والدليل الرسمي لهذه السنة لمحرك ${near.engine}. لا تعطِ الكمية كأنها مؤكدة: اسأل «${near.engine} لو ${engine}؟». إن كان ${near.engine} فالكمية من الدليل، وإن لم يتأكد فالكمية غير مؤكدة واملأ لحد علامة العصا`;
    }
  }
  // المحرك غير مذكور وللسنة أكثر من محرك رسمي: نبدأ بالأشيع في بطاقات المحلات لتلك السنوات
  // (سبورتاج 2023 في العراق 2.0 لا 1.6 تيربو)، لا بالأكثر سؤالاً.
  let commonEngine: string | undefined;
  const engs = new Set(rowsFound.map((r) => r.engine).filter(Boolean));
  let unlistedEngines: string[] = [];
  if (!engine && year && engs.size > 0) {
    const ff = await deps.admin.from('assistant_field_facts').select('engine').eq('make', mk).eq('model', model)
      .gte('year', year - 1).lte('year', year + 1).limit(500);
    const n = new Map<string, number>();
    const other = new Map<string, number>();
    for (const r of (ff.data ?? []) as { engine?: string }[]) {
      if (!r.engine) continue;
      const m = engs.has(r.engine) ? n : other;
      m.set(r.engine, (m.get(r.engine) ?? 0) + 1);
    }
    // إلنترا 2014: الدليل 1.8 و2.0، وفي العراق 1.6 كثير ولا يغطيه الدليل.
    unlistedEngines = [...other.entries()].filter(([, c]) => c >= 2).sort((a, b) => b[1] - a[1]).map(([e]) => e);
    const top = [...n.entries()].sort((a, b) => b[1] - a[1])[0];
    if (top && engs.size > 1) {
      commonEngine = top[0];
      rowsFound = [...rowsFound.filter((r) => r.engine === commonEngine), ...rowsFound.filter((r) => r.engine !== commonEngine)];
    }
  }
  const hit = rowsFound.find((r) => r.confidence === 'verified' || r.locked) ?? rowsFound[0];
  const otherEngines = engine ? [] : [...new Set(rowsFound.map((r) => r.engine).filter((e) => e && e !== hit?.engine))];
  const extraGuide = { from: 'guide', ...(otherEngines.length ? { other_engines: otherEngines, note: 'المحرك غير محدد: هذا الأشيع، واذكر البقية' } : {}) };
  const trusted = hit && (hit.confidence === 'verified' || hit.locked);
  // الدليل القديم فيه زيت المحرك فقط: يُعاد البحث مرة لملء بقية السوائل.
  if (trusted && (hit.fluids || deps.noRefresh)) {
    await deps.admin.from('assistant_car_specs').update({ hits: Number(hit.hits ?? 0) + 1 }).eq('id', hit.id);
    const row = toRow(hit, mk, model);
    if (engineMismatch) {
      // محركان مختلفان (HR15DE 3.0 لتر وHR16DE 4.1): الكمية مشروطة بالمحرك، لا جواباً مؤكداً.
      row.engine_note = engineMismatch;
      if (row.capacity_l != null) row.capacity_if_engine = `${row.capacity_l} لتر إذا كان المحرك ${hit.engine}`;
      delete row.capacity_l;
    }
    // التاهو 5.3 و6.2 بنفس الزيت والكمية في الدليل: الجواب للمحركين، بلا سؤال على العامل.
    const sameAll = otherEngines.length > 0 && rowsFound.every((r) => (r.confidence === 'verified' || r.locked) &&
      Number(r.oil_capacity_l) === Number(hit.oil_capacity_l) && r.viscosity_primary === hit.viscosity_primary);
    if (commonEngine && commonEngine === hit.engine && !sameAll) row.engine_pick = `المحرك لم يُذكر، و${hit.engine} هو الأشيع في محلات نابو لهذه السنوات`;
    if (!engine && !sameAll && otherEngines.length) {
      const others = rowsFound.filter((r) => r.engine && r.engine !== hit.engine && (r.confidence === 'verified' || r.locked) && r.oil_capacity_l);
      if (others.length) row.other_engines_capacity = `لو محركها غير ${hit.engine} فالكمية تختلف: ` + others.map((r) => `${r.engine}: ${Number(r.oil_capacity_l)} لتر${r.viscosity_primary && r.viscosity_primary !== hit.viscosity_primary ? ` ${r.viscosity_primary}` : ''}`).join('، ');
    }
    if (unlistedEngines.length) row.unlisted_engine = `في المحلات محرك ${unlistedEngines.join(' و')} أيضاً والدليل لا يغطيه: إن كان المحرك ${unlistedEngines.join(' أو ')} فهذه الكمية لا تنطبق، واسأل عن المحرك`;
    if (sameAll) row.same_all_engines = `نفس الزيت والكمية لمحركات ${[hit.engine, ...otherEngines].join(' و')}`;
    return { result: ok([row], sameAll ? { from: 'guide' } : extraGuide), usage: ZERO_USAGE, usedWeb: false };
  }

  // مصدر واحد حديث (أقل من 30 يوماً) بسوائله: لا يُعاد البحث مع كل سؤال، فلا تتكرر الكلفة.
  // الموثّق صار من الكتالوج الرسمي فقط، فأغلب الصفوف ستبقى مصدراً واحداً.
  const fresh = hit && hit.confidence === 'single_source' && hit.fluids &&
    Date.now() - Date.parse(String(hit.updated_at ?? hit.created_at ?? 0)) < 30 * 86_400_000;
  if (fresh) {
    await deps.admin.from('assistant_car_specs').update({ hits: Number(hit.hits ?? 0) + 1 }).eq('id', hit.id);
    return { result: ok([toRow(hit, mk, model)], extraGuide), usage: ZERO_USAGE, usedWeb: false };
  }

  // غائب، أو بمصدر واحد قديم فيُعاد فحصه وقد يرتقي.
  let r: ChatResult;
  try {
    r = deps.search ? await deps.search({ ...q, make: mk, model }) : await webSearch({ ...q, make: mk, model }, deps.timeoutMs);
    lastSearchDebug = { text: r.text.slice(0, 1500), sources: (r.sources ?? []).length, finish: r.finish };
  } catch (e) {
    lastSearchDebug = {
      error: e instanceof Error ? e.message.slice(0, 300) : String(e).slice(0, 300),
      detail: (e as { detail?: string; status?: number }).detail ?? null,
      status: (e as { status?: number }).status ?? null,
    };
    if (hit) return { result: ok([toRow(hit, mk, model)], extraGuide), usage: ZERO_USAGE, usedWeb: false };
    return { result: { ok: false, tool: 'car_spec', error: 'search_failed' }, usage: ZERO_USAGE, usedWeb: true };
  }
  const facts = parseFacts(r.text);
  const sources = r.sources ?? [];
  const conf = facts ? grade(facts, sources, mk) : 'unverified';
  if (hit && trusted && (!facts || conf === 'unverified')) {
    // زيت المحرك الموثّق يبقى. السوائل من نفس البحث تُحفظ إن وُجدت، وإلا {}
    // حتى لا يُعاد البحث مع كل سؤال.
    const fill = { fluids: facts?.fluids ?? {}, updated_at: new Date().toISOString() };
    await deps.admin.from('assistant_car_specs').update(fill).eq('id', hit.id);
    return { result: ok([toRow({ ...hit, ...fill }, mk, model)], extraGuide), usage: r.usage, usedWeb: true };
  }
  if (!facts || conf === 'unverified') {
    if (hit) return { result: ok([toRow(hit, mk, model)], extraGuide), usage: r.usage, usedWeb: true };
    return {
      result: ok([], { confidence: 'unverified', note: 'المصادر متعارضة أو غير كافية' }),
      usage: r.usage,
      usedWeb: true,
    };
  }

  const fetched = new Date().toISOString();
  const srcUrls = new Set((facts.per_source ?? []).map((p) => p.url));
  const srcList = [...sources.filter((s) => srcUrls.size === 0 || srcUrls.has(s.url)), ...[...srcUrls].filter((u) => !sources.some((s) => s.url === u)).map((url) => ({ url, title: domainOf(url) }))]
    .slice(0, 5).map((s) => ({ url: s.url, title: s.title || domainOf(s.url), fetched_at: fetched }));
  const y = year ?? new Date().getFullYear();
  const row: SpecRow = {
    make: mk,
    model,
    year_from: Math.min(facts.year_from ?? y, y),
    year_to: Math.max(facts.year_to ?? y, y),
    engine: engine ?? (hit?.engine as string | null | undefined) ?? null,
    fuel: ['petrol', 'diesel', 'hybrid'].includes(q.fuel ?? '') ? q.fuel : null,
    oil_capacity_l: facts.capacity_l,
    viscosity_primary: facts.viscosity_primary,
    viscosity_alt: facts.viscosity_alt ?? null,
    oil_spec: facts.oil_spec ?? null,
    oil_filter_refs: facts.filter_refs ?? [],
    interval_km: facts.interval_km && facts.interval_km >= 1000 && facts.interval_km <= 50000 ? Math.round(facts.interval_km) : null,
    fluids: facts.fluids ?? (hit?.fluids as Fluids | undefined) ?? null,
    sources: srcList,
    confidence: conf,
    hits: Number(hit?.hits ?? 0) + 1,
    updated_at: fetched,
  };
  if (hit && trusted) {
    // صف موثّق أو مقفول: زيت المحرك فيه يبقى، والبحث يضيف السوائل فقط.
    const fill = { fluids: row.fluids, hits: row.hits, updated_at: fetched, ...(hit.engine ? {} : engine ? { engine } : {}) };
    await deps.admin.from('assistant_car_specs').update(fill).eq('id', hit.id);
    return { result: ok([toRow({ ...hit, ...fill }, mk, model)], { ...extraGuide, from: 'guide' }), usage: r.usage, usedWeb: true };
  }
  if (hit) {
    await deps.admin.from('assistant_car_specs').update(row).eq('id', hit.id);
  } else {
    await deps.admin.from('assistant_car_specs').insert(row);
  }
  return { result: ok([toRow(row, mk, model)], { from: 'web' }), usage: r.usage, usedWeb: true };
}

function ok(rows: Record<string, unknown>[], extra: Record<string, unknown>): Record<string, unknown> {
  return {
    ok: true,
    tool: 'car_spec',
    rows,
    total: rows.length,
    source: 'من دليل نابو للسيارات',
    as_of: new Date().toISOString(),
    extra,
  };
}
