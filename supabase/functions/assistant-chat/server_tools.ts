/**
 * أدوات تُنفَّذ في الدالة لا على الهاتف (4.9، م1-13، م1-18).
 *
 * الهاتف لا يعرفها في سجله، فيعلنها الخادم بنفسه لمستوى «كامل». نتيجتها تُرسل
 * مع حدث tool_call في الحقل result، فيضعها الهاتف في المحادثة كما هي بدل أن
 * ينفّذ شيئاً، وتكمل الخطوة التالية عادياً.
 */
import type { SupabaseClient } from 'https://esm.sh/@supabase/supabase-js@2.49.1';
import { chat, type Usage, ZERO_USAGE } from '../_shared/llm.ts';
import { sendOpsMail } from '../_shared/ops_mail.ts';
import { sanitizeForLog } from '../_shared/sanitize.ts';
import { carSpec, type LookupDeps, norm, normEngine, normMake } from './car_spec.ts';
import { capacityGap, capacityRange } from './car_spec.ts';
import { applyOrigin, ORIGINS, originGuess, practiceSummary, vehicleKey } from './field_practice.ts';
import { decodeVin } from './vin.ts';
import { checkMemoryText, MEMORY_LIMIT } from './knowledge.ts';
import { buildInvoiceRead, invoiceReadMessages, invoiceToolResult } from './invoice_read.ts';

export const SERVER_TOOLS = new Set(['car_spec', 'vin_decode', 'vehicle_profile', 'support_handoff', 'memory_save', 'read_supplier_invoice']);

export type ServerToolCtx = {
  admin: SupabaseClient;
  tenantId: string;
  userId: string;
  roleKey: string;
  routeId: string | null;
  isDemo?: boolean;
  /** من حفظ المعلومة: «المالك» أو «موظف». الاسم لا يصل الخادم (ق35). */
  createdBy?: string | null;
  search?: LookupDeps['search'];
  /** فكّ الشاصي (الاختبارات تمرّر بديلاً عن الشبكة). */
  fetchFn?: typeof fetch;
  searchTimeoutMs?: number;
  /** آخر صورة في المحادثة (لقراءة فاتورة المورّد). */
  image?: string | null;
};

export type ServerToolOut = { result: Record<string, unknown>; usage: Usage; usedWeb: boolean };

export async function runServerTool(name: string, args: Record<string, unknown>, ctx: ServerToolCtx): Promise<ServerToolOut> {
  try {
    if (name === 'read_supplier_invoice') {
      if (!ctx.image) return fail(name, 'no_image');
      // ح3: قراءة مستقلة بدرجة حرارة 0، ثم التطبيع والتصنيف والتحقق بقواعد ثابتة.
      const r = await chat({ messages: invoiceReadMessages(ctx.image), maxTokens: 3000, temperature: 0, json: true }, 60_000);
      const read = buildInvoiceRead(r.text);
      if (read.lines.length === 0) return { result: { ok: false, tool: name, error: 'no_lines' }, usage: r.usage, usedWeb: false };
      return { result: invoiceToolResult(read), usage: r.usage, usedWeb: false };
    }
    if (name === 'vin_decode') {
      const d = await decodeVin(String(args.vin ?? ''), { admin: ctx.admin, fetchFn: ctx.fetchFn });
      if (!d) return fail(name, 'bad_vin');
      const car = { vin: d.vin, make: d.make, model: d.model, year: d.year, engine: d.engine, engine_code: d.engine_code,
        cylinders: d.cylinders, fuel: d.fuel, trim: d.trim, country: d.country };
      const guess = originGuess(d.level, d.check_ok);
      if (d.level === 'full' && d.make && d.model) {
        // عرفنا السيارة كاملة: مواصفاتها في نفس الأداة، فبطاقة car_spec تظهر كما هي.
        const prof = await loadProfile(ctx, d.vin);
        const spec = await carSpecIraq(
          { make: d.make, model: d.model, year: d.year, engine: d.engine, fuel: d.fuel },
          { ...prof, odometer_km: args.odometer_km },
          ctx,
        );
        const extra = (spec.result.extra ?? {}) as Record<string, unknown>;
        return { ...spec, result: { ...spec.result, extra: { ...extra, vin_car: car, vin_check_ok: d.check_ok,
          ...(!prof.origin && guess ? { origin_guess: guess } : {}), vehicle_key: d.vin } } };
      }
      return {
        result: {
          ok: d.level !== 'none',
          tool: name,
          rows: [car],
          total: 1,
          source: 'رقم الشاصي',
          extra: {
            level: d.level,
            ...(d.check_ok === false ? { warning: 'رقم التحقق لا يطابق: غالباً خانة مقروءة غلط، اطلب إعادة الرقم' } : {}),
            need: d.level === 'none' ? 'الرقم غير معروف: اسأل عن الشركة والموديل' : 'نعرف الشركة والسنة فقط: اسأل سؤالاً واحداً عن الموديل والمحرك ثم car_spec',
          },
        },
        usage: ZERO_USAGE,
        usedWeb: false,
      };
    }
    if (name === 'car_spec') {
      const year = Number(args.year);
      const prof = await loadProfile(ctx, args.vehicle_key);
      return await carSpecIraq({
        make: String(args.make ?? ''),
        model: String(args.model ?? ''),
        year: Number.isFinite(year) ? year : undefined,
        engine: args.engine ? String(args.engine) : undefined,
        fuel: args.fuel ? String(args.fuel) : undefined,
        nickname: args.nickname ? String(args.nickname).slice(0, 60) : undefined,
      }, {
        origin: str(args.origin) ?? prof.origin,
        swapped_engine: str(args.swapped_engine) ?? prof.swapped_engine,
        swapped_gear: str(args.swapped_gear) ?? prof.swapped_gear,
        odometer_km: args.odometer_km,
      }, ctx);
    }
    if (name === 'vehicle_profile') {
      const key = vehicleKey(args.vehicle_key);
      if (!key) return fail(name, 'bad_args:vehicle_key');
      const origin = str(args.origin);
      if (origin && !(ORIGINS as readonly string[]).includes(origin)) return fail(name, 'bad_args:origin');
      const row = {
        tenant_id: ctx.tenantId, vehicle_key: key, updated_at: new Date().toISOString(),
        ...(origin ? { origin } : {}),
        ...(str(args.swapped_engine) ? { swapped_engine: str(args.swapped_engine)!.slice(0, 40) } : {}),
        ...(str(args.swapped_gear) ? { swapped_gear: str(args.swapped_gear)!.slice(0, 60) } : {}),
        ...(str(args.note) ? { note: str(args.note)!.slice(0, 200) } : {}),
      };
      if (ctx.isDemo) return { result: { ok: true, tool: name, rows: [row], total: 1, source: 'ملف السيارة', extra: { saved: false, demo: true } }, usage: ZERO_USAGE, usedWeb: false };
      const { error } = await ctx.admin.from('assistant_vehicle_profile').upsert(row, { onConflict: 'tenant_id,vehicle_key' });
      if (error) return fail(name, 'failed');
      const { tenant_id: _t, ...shown } = row;
      return { result: { ok: true, tool: name, rows: [shown], total: 1, source: 'ملف السيارة', extra: { saved: true } }, usage: ZERO_USAGE, usedWeb: false };
    }
    if (name === 'memory_save') {
      const chk = checkMemoryText(String(args.text ?? ''));
      if (!chk.ok) return fail(name, chk.error);
      const { count } = await ctx.admin
        .from('assistant_shop_memory')
        .select('id', { count: 'exact', head: true })
        .eq('tenant_id', ctx.tenantId);
      if ((count ?? 0) >= MEMORY_LIMIT) return fail(name, 'memory_full');
      const { data, error } = await ctx.admin
        .from('assistant_shop_memory')
        .insert({ tenant_id: ctx.tenantId, text: chk.text, created_by: ctx.createdBy?.slice(0, 80) ?? null })
        .select('id')
        .single();
      if (error || !data) return fail(name, 'failed');
      return {
        result: { ok: true, tool: name, rows: [{ id: data.id, text: chk.text }], total: 1, source: 'ذاكرة المحل', extra: { saved: true } },
        usage: ZERO_USAGE,
        usedWeb: false,
      };
    }
    if (name === 'support_handoff') {
      // بلا أرقام مالية ولا هواتف ولا أسماء: نفس تنظيف السجل.
      const summary = sanitizeForLog(String(args.summary ?? ''), { maxLength: 600 }).trim();
      if (!summary) return fail(name, 'bad_args:missing_summary');
      const { data: row, error } = await ctx.admin.from('assistant_support_requests').insert({
        tenant_id: ctx.tenantId,
        user_id: /^[0-9a-f-]{36}$/i.test(ctx.userId) ? ctx.userId : null,
        role_key: ctx.roleKey.slice(0, 40),
        route_id: ctx.routeId?.slice(0, 80) ?? null,
        summary,
      }).select('id').single();
      if (error) return fail(name, 'failed');
      // م5-10: تنبيه فوري لفريق نابو بالبريد. الطلب محفوظ حتى لو فشل البريد.
      await notifySupport(ctx, Number(row?.id), summary);
      return {
        result: { ok: true, tool: name, rows: [{ sent: true }], total: 1, source: 'أُرسل لفريق نابو', extra: {} },
        usage: ZERO_USAGE,
        usedWeb: false,
      };
    }
  } catch {
    return fail(name, 'failed');
  }
  return fail(name, 'unknown_tool');
}

async function notifySupport(ctx: ServerToolCtx, id: number, summary: string): Promise<void> {
  try {
    const { data } = await ctx.admin.from('ops_edge_cron_config').select('value').eq('key', 'assistant_support_email')
      .maybeSingle();
    const to = String(data?.value ?? '').trim();
    if (!to) return;
    const text = [
      'طلب دعم جديد من مساعد نابو.',
      `المحل: ${ctx.tenantId}`,
      `الدور: ${ctx.roleKey}`,
      `الشاشة: ${ctx.routeId ?? '—'}`,
      '',
      summary,
      '',
      'التفاصيل في لوحة الإدارة ← معرفة المساعد ← طلبات الدعم.',
    ].join('\n');
    const r = await sendOpsMail(to, `دعم المساعد #${id}`, text);
    if (r.ok && Number.isFinite(id)) {
      await ctx.admin.from('assistant_support_requests').update({ notified_at: new Date().toISOString() }).eq('id', id);
    } else if (!r.ok) {
      console.warn('support mail failed', r.detail);
    }
  } catch { /* الطلب محفوظ، والبريد ليس حرجاً */ }
}

function fail(tool: string, error: string): ServerToolOut {
  return { result: { ok: false, tool, error }, usage: ZERO_USAGE, usedWeb: false };
}

const str = (v: unknown): string | undefined => (typeof v === 'string' && v.trim() ? v.trim() : undefined);

type Profile = { origin?: string; swapped_engine?: string; swapped_gear?: string };

/** ملف السيارة المحفوظ لهذا المحل (الوارد، بدل مكينة/كير). */
async function loadProfile(ctx: ServerToolCtx, key: unknown): Promise<Profile> {
  const k = vehicleKey(key);
  if (!k) return {};
  const { data } = await ctx.admin.from('assistant_vehicle_profile').select('origin, swapped_engine, swapped_gear')
    .eq('tenant_id', ctx.tenantId).eq('vehicle_key', k).maybeSingle();
  return data ? { origin: data.origin ?? undefined, swapped_engine: data.swapped_engine ?? undefined, swapped_gear: data.swapped_gear ?? undefined } : {};
}

/**
 * car_spec للسيارة العراقية (ق3/ق4): المكينة المبدّلة تُبحث بدل الأصلية، الوارد يختار تنبيه
 * الدليل، الكير المبدّل يلغي زيت الكير الأصلي، ثم ما تضعه المحلات فعلاً بعد الرسمي.
 */
async function carSpecIraq(
  q: Parameters<typeof carSpec>[0],
  p: Profile & { odometer_km?: unknown },
  ctx: ServerToolCtx,
): Promise<ServerToolOut> {
  const swapEngine = normEngine(p.swapped_engine) ?? (p.swapped_engine ? p.swapped_engine : null);
  const out = await carSpec(swapEngine ? { ...q, engine: swapEngine } : q, { admin: ctx.admin, search: ctx.search, timeoutMs: ctx.searchTimeoutMs });
  const res = out.result;
  const rows = (res.rows ?? []) as Record<string, unknown>[];
  if (!res.ok || !rows.length) return out;
  let row = rows[0];
  const src = String(row.source ?? '');
  row = applyOrigin(row, src.includes('الأمريكي') ? 'official:US' : src.includes('الشرق الأوسط') ? 'official:ME' : '', p.origin);
  if (p.swapped_engine) row.engine_swap = `مكينة مبدّلة (${p.swapped_engine}): الزيت والكمية للمكينة المركّبة لا الأصلية`;
  if (p.swapped_gear) {
    delete row.gear_oil;
    row.gear_swap = `كير مبدّل (${p.swapped_gear}): زيت الكير حسب الكير المركّب، اسأل عن نوعه إن لم يُعرف`;
  }
  const odo = Number(p.odometer_km);
  const eng = normEngine(String(row.engine ?? q.engine ?? '')) ?? null;
  // الشركة والموديل بعد فهم الاسم الدارج: من عنوان الصف «hyundai elantra 2021–2025».
  const base = String(row.model ?? '').replace(/\s+\d{4}(–\d{4})?$/, '');
  const mk = normMake(q.make);
  const [sMake, sModel] = base.startsWith(`${mk} `) ? [mk, base.slice(mk.length + 1)] : [base.split(' ')[0], base.split(' ').slice(1).join(' ')];
  const { data: stats } = await ctx.admin.rpc('assistant_field_stats', {
    p_make: sMake, p_model: norm(sModel), p_engine: eng,
    p_odo: Number.isFinite(odo) && odo > 0 ? Math.round(odo) : null,
  });
  let practice = practiceSummary(stats);
  let statsUsed = stats as { liters_median?: number } | null;
  // محلات قليلة لهذا المحرك: نأخذ عُرف كل محركات الموديل، ونقول ذلك.
  if (!practice && eng) {
    const { data: all } = await ctx.admin.rpc('assistant_field_stats', {
      p_make: sMake, p_model: norm(sModel), p_engine: null,
      p_odo: Number.isFinite(odo) && odo > 0 ? Math.round(odo) : null,
    });
    const p2 = practiceSummary(all);
    if (p2) { practice = { ...p2, scope: 'عُرف المحلات لكل محركات الموديل، لا لهذا المحرك وحده' }; statsUsed = all as typeof statsUsed; }
  }
  if (!q.engine && row.engine && !row.same_all_engines && !row.engine_pick) row.engine_note = `المحرك لم يُذكر، والجواب لمحرك ${row.engine}: اسأل عن المحرك إن لم تتأكد`;
  // لزوجة المحلات غير المذكورة في الدليل (سبورتاج 2023: الدليل 5W-30 والمحلات 10W-30): تُقال عُرفاً لا بديلاً معتمداً.
  if (practice && /دليل|رسمي/.test(String(row.source ?? ''))) {
    const manual = new Set(JSON.stringify([row.oil, row.oil_alt, row.allowed_alt, row.viscosity_alt]).match(/\d+W-\d+/g) ?? []);
    const off = ((statsUsed as { viscosity?: { v: string }[] } | null)?.viscosity ?? []).map((x) => x.v).filter((v) => v && !manual.has(v));
    if (manual.size && off.length) practice = { ...practice, not_in_manual: `${off.join(' و')}: عُرف المحلات، وغير مذكورة في الدليل لهذا المحرك` };
  }
  const gap = capacityGap(row.capacity_l, statsUsed?.liters_median);
  if (gap) row.capacity_gap = gap;
  // بلا دليل رسمي: السعة مدى بين المصدر وعُرف المحلات، لا رقماً واحداً يوهم بالدقة.
  const range = capacityRange(row, statsUsed?.liters_median);
  if (range) { row.capacity_range = range; delete row.capacity_l; }
  const extra = (res.extra ?? {}) as Record<string, unknown>;
  return { ...out, result: { ...res, rows: [row, ...rows.slice(1)], extra: { ...extra, ...(practice ? { field_practice: practice } : {}) } } };
}
