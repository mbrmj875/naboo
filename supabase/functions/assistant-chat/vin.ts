/**
 * فكّ رقم الشاصي (VIN) — docs/specs/assistant_vin_fluids_plan_ar.md ش1.
 *
 * - من الرقم نفسه بلا شبكة: الصانع (أول 3 خانات) وبلد الصنع والسنة (الخانة 10).
 * - ثم NHTSA المجاني: الموديل وحجم المحرك ورمزه. يعرف الأمريكية والكورية جيداً،
 *   ولا يعرف أغلب الخليجية المصنوعة في آسيا (مقاس 2026-12-01)، فترجع «جزئي».
 * - النتيجة تُحفظ في assistant_vin_cache فلا يُسأل الرقم مرتين.
 */
import type { SupabaseClient } from 'https://esm.sh/@supabase/supabase-js@2.49.1';

export type VinDecoded = {
  vin: string;
  make?: string;
  model?: string;
  year?: number;
  engine?: string;
  engine_code?: string;
  cylinders?: number;
  fuel?: 'petrol' | 'diesel' | 'hybrid';
  trim?: string;
  country?: string;
  level: 'full' | 'partial' | 'none';
  check_ok?: boolean;
};

/** قراءة الصورة تخلط O بـ0 وI بـ1 وQ بـ0؛ هذه الحروف ممنوعة في الشاصي أصلاً. */
export function cleanVin(raw: string): string {
  return raw.toUpperCase().replace(/[\s\-_.]/g, '').replace(/O/g, '0').replace(/Q/g, '0').replace(/I/g, '1');
}

export function isVin(v: string): boolean {
  return /^[A-HJ-NPR-Z0-9]{17}$/.test(v);
}

const TRANSLIT: Record<string, number> = {
  A: 1, B: 2, C: 3, D: 4, E: 5, F: 6, G: 7, H: 8, J: 1, K: 2, L: 3, M: 4, N: 5, P: 7, R: 9,
  S: 2, T: 3, U: 4, V: 5, W: 6, X: 7, Y: 8, Z: 9,
};
const WEIGHTS = [8, 7, 6, 5, 4, 3, 2, 10, 0, 9, 8, 7, 6, 5, 4, 3, 2];

/** خانة التحقق (التاسعة) إلزامية لسيارات أمريكا الشمالية فقط. */
export function checkDigitOk(v: string): boolean {
  let sum = 0;
  for (let i = 0; i < 17; i++) {
    const c = v[i];
    const n = /\d/.test(c) ? Number(c) : TRANSLIT[c];
    if (n == null) return false;
    sum += n * WEIGHTS[i];
  }
  const r = sum % 11;
  return v[8] === (r === 10 ? 'X' : String(r));
}

const YEAR_CODES = 'ABCDEFGHJKLMNPRSTVWXY';

/** الخانة العاشرة: دورة 30 سنة، نختار الأحدث الذي لا يتجاوز السنة القادمة. */
export function vinYear(v: string, now = new Date().getFullYear()): number | undefined {
  const c = v[9];
  let y: number | undefined;
  const i = YEAR_CODES.indexOf(c);
  if (i >= 0) y = 2010 + i;
  else if (/[1-9]/.test(c)) y = 2000 + Number(c);
  if (y == null) return undefined;
  while (y > now + 1) y -= 30;
  return y;
}

/** أشهر رموز الصانعين في العراق. الأطول يُطابق أولاً. */
const WMI: Record<string, string> = {
  JT: 'toyota', '4T': 'toyota', '5T': 'toyota', '2T': 'toyota', MR0: 'toyota', MR1: 'toyota', MR2: 'toyota', AHT: 'toyota', NMT: 'toyota',
  JTH: 'lexus', JTJ: 'lexus', '2T2': 'lexus',
  KMH: 'hyundai', '5NP': 'hyundai', '5NM': 'hyundai', KM8: 'hyundai', MAL: 'hyundai', KMF: 'hyundai', NLH: 'hyundai',
  KNA: 'kia', KND: 'kia', KNM: 'kia', '5XX': 'kia', '5XY': 'kia', U5Y: 'kia',
  JN: 'nissan', '1N': 'nissan', '3N': 'nissan', '5N1': 'nissan', MNT: 'nissan', VSK: 'nissan',
  JH: 'honda', '1HG': 'honda', '2HG': 'honda', '19X': 'honda', '5J6': 'honda', '5FN': 'honda', SHH: 'honda', MRH: 'honda',
  '1G1': 'chevrolet', '1GN': 'chevrolet', '1GC': 'chevrolet', '2G1': 'chevrolet', '3G1': 'chevrolet', KL1: 'chevrolet', KL7: 'chevrolet', '1GT': 'gmc', '1GK': 'gmc', '1GD': 'gmc',
  '1FA': 'ford', '1FM': 'ford', '1FT': 'ford', '3FA': 'ford', '2FM': 'ford', MNB: 'ford',
  JM: 'mazda', JA: 'mitsubishi', ML3: 'mitsubishi', MMB: 'mitsubishi', MMC: 'mitsubishi',
  WDB: 'mercedes', WDD: 'mercedes', WDC: 'mercedes', W1K: 'mercedes', W1N: 'mercedes',
  WBA: 'bmw', WBS: 'bmw', '5UX': 'bmw', WVW: 'volkswagen', WVG: 'volkswagen',
  JS: 'suzuki', MA3: 'suzuki', LVV: 'chery', L6T: 'geely', LS5: 'changan', LGW: 'haval', VF3: 'peugeot', VF1: 'renault',
  '2C3': 'chrysler', '1C4': 'jeep', '2C4': 'dodge', '1C6': 'ram', '3C6': 'ram', '1J4': 'jeep', '1J8': 'jeep', JF: 'subaru', JAL: 'isuzu', MPA: 'isuzu',
};

const COUNTRY: [RegExp, string][] = [
  [/^MR|^MN|^MM|^ML/, 'تايلاند'], [/^MA|^MB|^MC|^MD|^ME/, 'الهند'], [/^J/, 'اليابان'], [/^K/, 'كوريا'],
  [/^[1-5]/, 'أمريكا الشمالية'], [/^L/, 'الصين'], [/^W/, 'ألمانيا'], [/^S/, 'بريطانيا'], [/^VF|^VR/, 'فرنسا'],
  [/^VS/, 'إسبانيا'], [/^Z/, 'إيطاليا'], [/^A/, 'جنوب أفريقيا'], [/^N[L-R]/, 'تركيا'], [/^U/, 'أوروبا'],
];

export function offlineDecode(v: string): VinDecoded {
  const make = WMI[v.slice(0, 3)] ?? WMI[v.slice(0, 2)];
  const country = COUNTRY.find(([re]) => re.test(v))?.[1];
  const year = vinYear(v);
  return { vin: v, make, year, country, level: make ? 'partial' : 'none' };
}

const MAKE_FIX: Record<string, string> = {
  'mercedes benz': 'mercedes', 'land rover': 'land rover', 'chevrolet truck': 'chevrolet', 'mini': 'mini',
};

function lowerMake(s: string): string {
  const n = s.trim().toLowerCase().replace(/[^a-z0-9]+/g, ' ').trim();
  return MAKE_FIX[n] ?? n;
}

/** NHTSA vPIC: يرجع null عند الفشل أو عدم المعرفة. */
export async function nhtsaDecode(v: string, fetchFn: typeof fetch = fetch, timeoutMs = 8000): Promise<Partial<VinDecoded> | null> {
  const ctrl = new AbortController();
  const t = setTimeout(() => ctrl.abort(), timeoutMs);
  try {
    const res = await fetchFn(`https://vpic.nhtsa.dot.gov/api/vehicles/DecodeVinValues/${v}?format=json`, { signal: ctrl.signal });
    if (!res.ok) return null;
    const j = await res.json() as { Results?: Record<string, string>[] };
    const r = j.Results?.[0];
    if (!r || !r.Make) return null;
    const disp = Number(r.DisplacementL);
    const fuelRaw = `${r.FuelTypePrimary ?? ''} ${r.ElectrificationLevel ?? ''}`.toLowerCase();
    const fuel = /diesel/.test(fuelRaw) ? 'diesel' : /hybrid|hev/.test(fuelRaw) ? 'hybrid' : /gasoline|flex/.test(fuelRaw) ? 'petrol' : undefined;
    const cyl = Number(r.EngineCylinders);
    return {
      make: lowerMake(r.Make),
      model: r.Model?.trim() || undefined,
      year: Number(r.ModelYear) || undefined,
      engine: Number.isFinite(disp) && disp > 0 ? disp.toFixed(1) : undefined,
      engine_code: r.EngineModel?.trim().slice(0, 40) || undefined,
      cylinders: Number.isFinite(cyl) && cyl > 0 ? cyl : undefined,
      fuel,
      trim: r.Trim?.trim().slice(0, 40) || undefined,
    };
  } catch {
    return null;
  } finally {
    clearTimeout(t);
  }
}

export type VinDeps = { admin: SupabaseClient; fetchFn?: typeof fetch };

export async function decodeVin(raw: string, deps: VinDeps): Promise<VinDecoded | null> {
  const v = cleanVin(raw);
  if (!isVin(v)) return null;
  const cached = await deps.admin.from('assistant_vin_cache').select('decoded').eq('vin', v).maybeSingle();
  if (cached.data?.decoded) return cached.data.decoded as VinDecoded;

  const off = offlineDecode(v);
  const northAmerica = /^[1-5]/.test(v);
  const net = await nhtsaDecode(v, deps.fetchFn);
  const out: VinDecoded = {
    ...off,
    ...Object.fromEntries(Object.entries(net ?? {}).filter(([, x]) => x != null)),
    vin: v,
    // سنة الشاصي أدق من قاعدة NHTSA إن اختلفتا (لا تختلف عادة).
    year: net?.year ?? off.year,
    level: net?.make && net?.model ? 'full' : (net?.make || off.make) ? 'partial' : 'none',
    check_ok: northAmerica ? checkDigitOk(v) : undefined,
  };
  // الشاصي الأمريكي برقم تحقق خاطئ غالباً قُرئ غلط: لا يُحفظ.
  if (out.level !== 'none' && out.check_ok !== false) {
    await deps.admin.from('assistant_vin_cache').upsert({ vin: v, decoded: out, source: net ? 'nhtsa' : 'offline' });
  }
  return out;
}
