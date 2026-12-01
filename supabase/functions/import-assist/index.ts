/**
 * خطة الاستيراد، المرحلة 2 (ق8): مساعد ربط أعمدة ملف الاستيراد.
 *
 * map_columns: العناوين + 20 سطراً على الأكثر ← لكل حقل رقم عمود أو null مع
 * درجة ثقة. لا يُحفظ شيء من الملف، ولا يُكتب في السجل. التطبيق يعرض
 * الاقتراح في شاشة الربط ثم المعاينة، فلا يُكتب شيء بلا موافقة صاحب المحل.
 * read_page (المرحلة 4): صورة صفحة دفتر أو كشف (أو صفحة PDF رسمها التطبيق)
 * ← جدول نصي. الخلايا تُنسخ حرفياً، والرقم غير الواضح يبقى فارغاً ويُعلَّم،
 * والسطر المشطوب يُعلَّم ولا يُحذف. الصورة لا تُحفظ. التطبيق يعرض كل سطر
 * بجانب صورته للتصحيح قبل المعاينة.
 * السقف: 30 استدعاءً يومياً لكل حساب (`import_assist_take`)، والصفحة استدعاء.
 */

import { createClient } from 'https://esm.sh/@supabase/supabase-js@2.49.1';
import { chat, deepseekKey, LlmError, parseChatJson } from '../_shared/llm.ts';

const MAX_ROWS = 20;
const MAX_COLS = 40;
const MAX_CELL = 60;
const ENTITIES = new Set(['product', 'customer', 'supplier', 'vehicle']);
const PAGE_MAX_ROWS = 150;
const PAGE_MAX_COLS = 12;
const PAGE_MAX_CELL = 80;
/** صورة JPEG أو PNG بترميز base64، حتى نحو 3 ميغابايت. */
const IMAGE_RE = /^data:image\/(jpeg|png);base64,[A-Za-z0-9+/=]+$/;
const IMAGE_MAX_CHARS = 4_200_000;

function cors(req: Request): HeadersInit {
  return {
    'Access-Control-Allow-Origin': req.headers.get('Origin') ?? '*',
    'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
    'Access-Control-Allow-Methods': 'POST, OPTIONS',
  };
}

function json(req: Request, body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...cors(req), 'Content-Type': 'application/json; charset=utf-8' },
  });
}

const cell = (v: unknown) => String(v ?? '').replace(/\s+/g, ' ').trim().slice(0, MAX_CELL);

export type Field = { key: string; label: string; required?: boolean };

export function buildPrompt(entity: string, fields: Field[], headers: string[], rows: string[][]): string {
  const cols = headers.map((h, i) => {
    const sample = rows.map((r) => r[i] ?? '').filter((v) => v !== '').slice(0, 6);
    return `${i}: «${h}» أمثلة: ${sample.map((s) => `«${s}»`).join('، ') || '(فارغ)'}`;
  });
  return [
    `ملف ${entity} من محل في العراق (عربي، لهجة عراقية، أو إنكليزي). اربط كل حقل بعمود.`,
    'الحقول:',
    ...fields.map((f) => `- ${f.key}: ${f.label}${f.required ? ' (مطلوب)' : ''}`),
    'الأعمدة:',
    ...cols,
    'القواعد: عمود واحد لحقل واحد. إن لم يوجد عمود مناسب فـ null. لا تخمّن من الاسم وحده إن خالفته الأمثلة.',
    'أرجع JSON فقط: {"map": {"<field>": {"col": رقم أو null, "confidence": 0..1}}}',
  ].join('\n');
}

/** يقبل ما يصح فقط: حقول معروفة، أعمدة في المدى، بلا تكرار (الأعلى ثقة يفوز). */
export function sanitizeMap(
  raw: unknown,
  fields: Field[],
  colCount: number,
): Record<string, { col: number; confidence: number }> {
  const out: Record<string, { col: number; confidence: number }> = {};
  const m = (raw && typeof raw === 'object' ? (raw as Record<string, unknown>).map : null) as
    | Record<string, unknown>
    | null;
  if (!m || typeof m !== 'object') return out;
  const known = new Set(fields.map((f) => f.key));
  const picks: { key: string; col: number; confidence: number }[] = [];
  for (const [key, v] of Object.entries(m)) {
    if (!known.has(key) || !v || typeof v !== 'object') continue;
    const o = v as Record<string, unknown>;
    const col = typeof o.col === 'number' ? Math.trunc(o.col) : NaN;
    if (!Number.isFinite(col) || col < 0 || col >= colCount) continue;
    let c = typeof o.confidence === 'number' ? o.confidence : 0.5;
    c = Math.max(0, Math.min(1, c));
    picks.push({ key, col, confidence: c });
  }
  picks.sort((a, b) => b.confidence - a.confidence);
  const used = new Set<number>();
  for (const p of picks) {
    if (used.has(p.col)) continue;
    used.add(p.col);
    out[p.key] = { col: p.col, confidence: p.confidence };
  }
  return out;
}

const ENTITY_AR: Record<string, string> = {
  product: 'مواد وأسعار',
  customer: 'زبائن وديونهم',
  supplier: 'موردين وأرصدتهم',
  vehicle: 'سيارات زبائن',
};

export function pagePrompt(entity: string): string {
  return [
    `أنت تقرأ صورة صفحة من دفتر أو كشف لمحل في العراق، والمتوقع فيها ${ENTITY_AR[entity] ?? 'جدول'}. الصفحة مكتوبة باليد أو مطبوعة.`,
    'أرجع JSON فقط بهذا الشكل:',
    '{"headers":["الاسم","المبلغ"],"rows":[["علي حسن","25000"]],"unclear":[[0,1]],"crossed":[3]}',
    'القواعد:',
    '- سطر لكل سطر مكتوب في الصفحة وبنفس الترتيب. لا تدمج سطرين ولا تقسم سطراً، ولا تضف سطراً غير موجود.',
    '- انسخ كل خلية حرفياً كما كُتبت. لا تترجم ولا تصحح ولا تكمل اسماً ناقصاً.',
    '- headers: عناوين الأعمدة إن كُتبت في الصفحة، وإلا أسماء وصفية قصيرة مثل «الاسم» و«المبلغ» و«الهاتف».',
    '- كل سطر بعدد خلايا العناوين نفسه؛ الخلية الفارغة "".',
    '- الأرقام بأرقام إنكليزية بلا فواصل (25,000 تكتب 25000، و٢٥ تكتب 25). إن كُتبت بالآلاف مختصرة (25 تعني 25 ألفاً) فانقلها كما هي.',
    '- رقم أو كلمة غير واضحة (ولو رقم واحد منها): اكتب "" وأضف [رقم السطر، رقم العمود] إلى unclear (العد من 0). لا تخمّن أي رقم أبداً، ولا تضع * أو ? أو … مكان رقم لم تتبيّنه.',
    '- السطر المشطوب: أي خط أفقي يمر فوق كلماته أو أرقامه، ولو على جزء منه (دين مسدَّد عادة). انقله كما هو وأضف رقمه إلى crossed. افحص كل سطر عن الشطب قبل أن تجيب.',
    '- تجاهل التاريخ في رأس الصفحة والتواقيع والرسوم. إن لم يكن في الصفحة جدول فأرجع rows فارغة.',
  ].join('\n');
}

function pageCell(v: unknown): string {
  if (typeof v !== 'string' && typeof v !== 'number') return '';
  return String(v)
    .replace(/[٠-٩]/g, (d) => String(d.charCodeAt(0) - 0x0660))
    .replace(/[۰-۹]/g, (d) => String(d.charCodeAt(0) - 0x06f0))
    .replace(/\s+/g, ' ')
    .trim()
    .slice(0, PAGE_MAX_CELL);
}

export type PageTable = {
  headers: string[];
  rows: string[][];
  unclear: [number, number][];
  crossed: number[];
};

/** يقبل جدولاً مستطيلاً فقط، والعلامات داخل المدى. */
export function sanitizePage(raw: unknown): PageTable {
  const o = (raw && typeof raw === 'object' ? raw : {}) as Record<string, unknown>;
  const rowsIn = Array.isArray(o.rows) ? o.rows.slice(0, PAGE_MAX_ROWS) : [];
  let headers = (Array.isArray(o.headers) ? o.headers : []).slice(0, PAGE_MAX_COLS).map(pageCell);
  const width = Math.min(
    PAGE_MAX_COLS,
    Math.max(headers.length, ...rowsIn.map((r) => (Array.isArray(r) ? r.length : 0)), 0),
  );
  if (width === 0) return { headers: [], rows: [], unclear: [], crossed: [] };
  headers = Array.from({ length: width }, (_, i) => headers[i] || `عمود ${i + 1}`);
  const rows = rowsIn.map((r) => {
    const cells = Array.isArray(r) ? r : [];
    return Array.from({ length: width }, (_, i) => pageCell(cells[i]));
  });
  const unclear: [number, number][] = [];
  const seen = new Set<string>();
  for (const u of Array.isArray(o.unclear) ? o.unclear : []) {
    if (!Array.isArray(u) || u.length < 2) continue;
    const r = Math.trunc(Number(u[0]));
    const c = Math.trunc(Number(u[1]));
    if (!(r >= 0 && r < rows.length && c >= 0 && c < width)) continue;
    const k = `${r}:${c}`;
    if (seen.has(k)) continue;
    seen.add(k);
    unclear.push([r, c]);
  }
  const crossed = [
    ...new Set(
      (Array.isArray(o.crossed) ? o.crossed : [])
        .map((x) => Math.trunc(Number(x)))
        .filter((x) => x >= 0 && x < rows.length),
    ),
  ].sort((a, b) => a - b);
  return { headers, rows, unclear, crossed };
}

if (import.meta.main) Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors(req) });
  if (req.method !== 'POST') return json(req, { error: 'method' }, 405);

  const auth = req.headers.get('Authorization') ?? '';
  const supabase = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_ANON_KEY')!, {
    global: { headers: { Authorization: auth } },
  });
  const { data: u, error: uErr } = await supabase.auth.getUser();
  if (uErr || !u?.user) return json(req, { error: 'auth' }, 401);

  let body: Record<string, unknown>;
  try {
    body = await req.json();
  } catch {
    return json(req, { error: 'bad_json' }, 400);
  }
  if (body.op !== 'map_columns' && body.op !== 'read_page') return json(req, { error: 'op' }, 400);
  const entity = String(body.entity ?? '');
  if (!ENTITIES.has(entity)) return json(req, { error: 'entity' }, 400);
  if (body.op === 'read_page') return await readPage(req, supabase, entity, body.image);
  const headers = (Array.isArray(body.headers) ? body.headers : []).slice(0, MAX_COLS).map(cell);
  if (headers.length === 0) return json(req, { error: 'headers' }, 400);
  const rows = (Array.isArray(body.rows) ? body.rows : [])
    .slice(0, MAX_ROWS)
    .map((r) => (Array.isArray(r) ? r.slice(0, MAX_COLS).map(cell) : []));
  const fields = (Array.isArray(body.fields) ? body.fields : [])
    .slice(0, 20)
    .filter((f): f is Field => !!f && typeof (f as Field).key === 'string')
    .map((f) => ({ key: f.key.slice(0, 30), label: cell(f.label), required: f.required === true }));
  if (fields.length === 0) return json(req, { error: 'fields' }, 400);

  if (!deepseekKey()) return json(req, { error: 'unavailable' }, 503);

  const { data: take, error: tErr } = await supabase.rpc('import_assist_take');
  if (tErr) return json(req, { error: 'cap_check' }, 500);
  if (!(take as { allowed?: boolean })?.allowed) {
    return json(req, {
      error: 'cap',
      messageAr: 'انتهت مساعدات اليوم (30). اربط الأعمدة يدوياً، أو حاول غداً.',
    }, 429);
  }

  try {
    const res = await chat({
      messages: [
        { role: 'system', content: 'تربط أعمدة جداول الاستيراد بحقول برنامج محل. JSON فقط.' },
        { role: 'user', content: buildPrompt(entity, fields, headers, rows) },
      ],
      json: true,
      temperature: 0,
      maxTokens: 600,
    }, 20_000);
    const parsed = parseChatJson(res.text);
    const map = sanitizeMap(parsed, fields, headers.length);
    return json(req, { map, used: (take as { used?: number }).used ?? null });
  } catch (e) {
    const code = e instanceof LlmError ? 'llm' : 'error';
    return json(req, { error: code }, 502);
  }
});

async function takeCall(
  req: Request,
  // deno-lint-ignore no-explicit-any
  supabase: any,
): Promise<Response | number | null> {
  const { data: take, error: tErr } = await supabase.rpc('import_assist_take');
  if (tErr) return json(req, { error: 'cap_check' }, 500);
  if (!(take as { allowed?: boolean })?.allowed) {
    return json(req, {
      error: 'cap',
      messageAr: 'انتهت مساعدات اليوم (30). أكمل غداً، أو اكتب الباقي في Excel.',
    }, 429);
  }
  return (take as { used?: number }).used ?? null;
}

async function readPage(
  req: Request,
  // deno-lint-ignore no-explicit-any
  supabase: any,
  entity: string,
  image: unknown,
): Promise<Response> {
  if (typeof image !== 'string' || image.length > IMAGE_MAX_CHARS || !IMAGE_RE.test(image)) {
    return json(req, { error: 'image', messageAr: 'الصورة كبيرة أو غير مدعومة. صوّر الصفحة مرة أخرى.' }, 400);
  }
  if (!deepseekKey()) return json(req, { error: 'unavailable' }, 503);
  const used = await takeCall(req, supabase);
  if (used instanceof Response) return used;
  try {
    const res = await chat({
      messages: [
        { role: 'system', content: pagePrompt(entity) },
        {
          role: 'user',
          content: [
            { type: 'text', text: 'اقرأ هذه الصفحة.' },
            { type: 'image_url', image_url: { url: image } },
          ],
        },
      ],
      json: true,
      temperature: 0,
      maxTokens: 6000,
    }, 90_000);
    const page = sanitizePage(parseChatJson(res.text));
    return json(req, { page, used });
  } catch (e) {
    const code = e instanceof LlmError ? 'llm' : 'error';
    return json(req, { error: code, messageAr: 'تعذّرت قراءة الصفحة. حاول مجدداً.' }, 502);
  }
}
