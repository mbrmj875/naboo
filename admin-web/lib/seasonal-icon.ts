/**
 * أيقونة المناسبات: إعداد `seasonal` داخل app_remote_config.config.
 * خطة: docs/specs/seasonal_app_icon_plan_ar.md
 *
 * دوال نقية بلا شبكة، تُستعمل في مسار الحفظ (الخادم) وفي بطاقة اللوحة (المتصفح).
 * نفس «قاعدة الاختيار» تُكتب في التطبيق (دارت) بالترتيب نفسه.
 */

export type SeasonalKey = "new_year" | "ramadan" | "eid_fitr";
export type SeasonalActive = SeasonalKey | "default";

export type SeasonalGreeting = { title: string; body: string };

export type SeasonalConfig = {
  kill: boolean;
  new_year: { enabled: boolean };
  ramadan: { on: boolean; changed_at: string | null };
  eid_fitr: { until: string | null };
  greetings: Record<SeasonalKey, SeasonalGreeting>;
};

export const SEASONAL_KEYS: SeasonalKey[] = ["new_year", "ramadan", "eid_fitr"];

export const SEASONAL_LABELS: Record<SeasonalActive, string> = {
  default: "الأيقونة الأصلية",
  new_year: "رأس السنة",
  ramadan: "رمضان",
  eid_fitr: "عيد الفطر",
};

export const GREETING_TITLE_MAX = 60;
export const GREETING_BODY_MAX = 300;

export const DEFAULT_GREETINGS: Record<SeasonalKey, SeasonalGreeting> = {
  new_year: {
    title: "سنة جديدة سعيدة",
    body: "كل عام وأنتم بخير، نتمنى لكم سنة مليئة بالخير والرزق. فريق نابو",
  },
  ramadan: {
    title: "رمضان كريم",
    body: "تقبّل الله صيامكم، وأعانكم على عملكم في هذا الشهر الفضيل. فريق نابو",
  },
  eid_fitr: {
    title: "عيد فطر مبارك",
    body: "كل عام وأنتم بخير، عيدكم سعيد ورزقكم وفير. فريق نابو",
  },
};

/** بغداد على +03:00 طوال السنة (لا توقيت صيفي منذ 2008). */
const BAGHDAD_OFFSET_MS = 3 * 60 * 60 * 1000;
const DAY_MS = 24 * 60 * 60 * 1000;
export const EID_DAYS = 4;
/** إطفاء رمضان من هذه الساعة فما بعد: أول أيام العيد هو اليوم التالي. */
export const EID_NEXT_DAY_FROM_HOUR = 12;

/** فترة رأس السنة ثابتة: 25/12 إلى 5/1 واليومان داخلها. */
export function isNewYearPeriod(now: Date): boolean {
  const b = new Date(now.getTime() + BAGHDAD_OFFSET_MS);
  const m = b.getUTCMonth() + 1;
  const d = b.getUTCDate();
  return (m === 12 && d >= 25) || (m === 1 && d <= 5);
}

/**
 * نهاية أيام العيد الأربعة: منتصف الليل بتوقيت بغداد بعد اليوم الرابع.
 * إطفاء بعد الظهر أو مساءً ← أول أيام العيد غداً. قبل الظهر ← اليوم نفسه.
 */
export function computeEidUntil(offAt: Date): string {
  const b = new Date(offAt.getTime() + BAGHDAD_OFFSET_MS);
  const dayStartUtcMs =
    Date.UTC(b.getUTCFullYear(), b.getUTCMonth(), b.getUTCDate()) -
    BAGHDAD_OFFSET_MS;
  const firstDay =
    b.getUTCHours() >= EID_NEXT_DAY_FROM_HOUR
      ? dayStartUtcMs + DAY_MS
      : dayStartUtcMs;
  return new Date(firstDay + EID_DAYS * DAY_MS).toISOString();
}

function str(v: unknown, max: number): string {
  return typeof v === "string" ? v.trim().slice(0, max) : "";
}

function isoOrNull(v: unknown): string | null {
  if (typeof v !== "string" || !v) return null;
  const t = Date.parse(v);
  return Number.isNaN(t) ? null : new Date(t).toISOString();
}

function obj(v: unknown): Record<string, unknown> {
  return v && typeof v === "object" && !Array.isArray(v)
    ? (v as Record<string, unknown>)
    : {};
}

/** قراءة آمنة: أي قيمة ناقصة أو مكسورة ← القيمة الآمنة (الأيقونة الأصلية). */
export function parseSeasonal(raw: unknown): SeasonalConfig {
  const o = obj(raw);
  const ny = obj(o.new_year);
  const rm = obj(o.ramadan);
  const eid = obj(o.eid_fitr);
  const gr = obj(o.greetings);
  const greetings = {} as Record<SeasonalKey, SeasonalGreeting>;
  for (const k of SEASONAL_KEYS) {
    const g = obj(gr[k]);
    greetings[k] = {
      title: str(g.title, GREETING_TITLE_MAX) || DEFAULT_GREETINGS[k].title,
      body: str(g.body, GREETING_BODY_MAX) || DEFAULT_GREETINGS[k].body,
    };
  }
  return {
    kill: o.kill === true,
    // رأس السنة مفعّل ما لم يُطفأ صراحةً.
    new_year: { enabled: ny.enabled !== false },
    ramadan: { on: rm.on === true, changed_at: isoOrNull(rm.changed_at) },
    eid_fitr: { until: isoOrNull(eid.until) },
    greetings,
  };
}

/** قاعدة الاختيار بالترتيب: أول شرط يصح يُطبَّق. */
export function activeOccasion(cfg: SeasonalConfig, now: Date): SeasonalActive {
  if (cfg.kill) return "default";
  if (cfg.ramadan.on) return "ramadan";
  if (cfg.eid_fitr.until && now.getTime() < Date.parse(cfg.eid_fitr.until)) {
    return "eid_fitr";
  }
  if (cfg.new_year.enabled && isNewYearPeriod(now)) return "new_year";
  return "default";
}

export type SeasonalAction =
  | { action: "ramadan_on" }
  | { action: "ramadan_off" }
  | { action: "end_eid" }
  | { action: "new_year"; enabled: boolean }
  | { action: "kill"; enabled: boolean }
  | { action: "greetings"; greetings: Partial<Record<SeasonalKey, SeasonalGreeting>> };

export function parseAction(raw: unknown): SeasonalAction | null {
  const o = obj(raw);
  switch (o.action) {
    case "ramadan_on":
    case "ramadan_off":
    case "end_eid":
      return { action: o.action };
    case "new_year":
    case "kill":
      if (typeof o.enabled !== "boolean") return null;
      return { action: o.action, enabled: o.enabled };
    case "greetings":
      return {
        action: "greetings",
        greetings: obj(o.greetings) as Partial<Record<SeasonalKey, SeasonalGreeting>>,
      };
    default:
      return null;
  }
}

export type ApplyResult =
  | { ok: true; config: SeasonalConfig }
  | { ok: false; error: string };

export function applySeasonalAction(
  cfg: SeasonalConfig,
  a: SeasonalAction,
  now: Date,
): ApplyResult {
  const nowIso = now.toISOString();
  const next: SeasonalConfig = structuredClone(cfg);
  switch (a.action) {
    case "ramadan_on":
      if (cfg.ramadan.on) return { ok: false, error: "رمضان مفعّل أصلاً" };
      next.ramadan = { on: true, changed_at: nowIso };
      // تشغيل رمضان أثناء العيد (ضغطة بالخطأ) يلغي العيد ويرجع رمضان.
      next.eid_fitr = { until: null };
      break;
    case "ramadan_off":
      if (!cfg.ramadan.on) return { ok: false, error: "رمضان مطفأ أصلاً" };
      next.ramadan = { on: false, changed_at: nowIso };
      next.eid_fitr = { until: computeEidUntil(now) };
      break;
    case "end_eid":
      if (activeOccasion({ ...cfg, kill: false }, now) !== "eid_fitr") {
        return { ok: false, error: "العيد غير فعّال الآن" };
      }
      next.eid_fitr = { until: nowIso };
      break;
    case "new_year":
      next.new_year = { enabled: a.enabled };
      break;
    case "kill":
      next.kill = a.enabled;
      break;
    case "greetings":
      for (const k of SEASONAL_KEYS) {
        const g = a.greetings[k];
        if (!g) continue;
        const title = str(g.title, GREETING_TITLE_MAX);
        const body = str(g.body, GREETING_BODY_MAX);
        if (!title || !body) {
          return { ok: false, error: `نص تهنئة ${SEASONAL_LABELS[k]} فارغ` };
        }
        next.greetings[k] = { title, body };
      }
      break;
  }
  return { ok: true, config: next };
}

/**
 * نهاية العيد للعرض: «آخر يوم: الاثنين 21/12 (ينتهي منتصف الليل)» بدل
 * «الثلاثاء 12:00 ص» المربكة. إن لم تكن النهاية منتصف ليل (إنهاء يدوي) يُعرض الوقت.
 */
export function formatEidEnd(iso: string | null): string {
  if (!iso) return "—";
  const t = Date.parse(iso);
  const b = new Date(t + BAGHDAD_OFFSET_MS);
  if (b.getUTCHours() !== 0 || b.getUTCMinutes() !== 0) return formatBaghdad(iso);
  const lastDay = new Date(t - 1).toLocaleDateString("ar-IQ-u-nu-latn", {
    timeZone: "Asia/Baghdad",
    weekday: "long",
    day: "numeric",
    month: "numeric",
  });
  return `آخر يوم: ${lastDay} (ينتهي منتصف الليل)`;
}

/** وقت بغداد للعرض، بأرقام غربية. */
export function formatBaghdad(iso: string | null): string {
  if (!iso) return "—";
  return new Date(iso).toLocaleString("ar-IQ-u-nu-latn", {
    timeZone: "Asia/Baghdad",
    weekday: "long",
    day: "numeric",
    month: "numeric",
    hour: "numeric",
    minute: "2-digit",
  });
}
