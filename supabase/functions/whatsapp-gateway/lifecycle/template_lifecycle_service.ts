/**
 * دورة حياة القوالب — تقرأ DefaultTemplateRegistry فقط؛ لا ترسل رسائل.
 */

import type { SupabaseClient } from 'https://esm.sh/@supabase/supabase-js@2.49.1';
import {
  getWhatsAppProvider,
  isOfficialTemplateTransport,
  parseTransportId,
} from '../providers/registry.ts';
import {
  oilChangeDefaultTemplates,
  type DefaultTemplateSpec,
} from './default_template_registry.ts';
import { writeClient } from '../admin_client.ts';
import { maybeNotifyTemplateStatus } from './template_status_email.ts';
import {
  OIL_CARD_LINES_TEMPLATE_KEY,
  oilCardLineTemplates,
} from './oil_card_lines.ts';
import { oilCardImageExampleBytes, oilCardImageTemplate } from './oil_card_image.ts';

/** قوالب بطاقة الغيار الجديدة: 8 أسطر + قالب الصورة، بنفس المفتاح. */
const OIL_CARD_SHAPE_TEMPLATES: DefaultTemplateSpec[] = [
  ...oilCardLineTemplates,
  oilCardImageTemplate,
];

/** ميتا يوقف حساب الواتساب مؤقتاً لكثرة الطلبات (#80008): كل نداء إضافي يمدد الإيقاف. */
export function isMetaRateLimited(detail: string | null | undefined): boolean {
  return /80008|too many calls/i.test(String(detail ?? ''));
}

/**
 * حالة القالب بعد محاولة رفعه. فشل الرفع أو تعذّر السؤال لا يُنزل قالباً
 * معتمداً أو قيد المراجعة إلى «بانتظار» (المركز الألماني 2026-12-15: إعادة
 * رفع بعد تبديل الربط أوقفت الإرسال بقوالب مقبولة).
 */
export function nextTemplateStatus(args: {
  previous: string | null | undefined;
  ensuredOk: boolean;
  ensuredStatus?: string | null;
  remoteOk: boolean;
  remoteStatus?: string | null;
}): string {
  const remote = String(args.remoteStatus ?? '');
  if (args.remoteOk && remote && remote !== 'unknown' && remote !== 'none') {
    return remote;
  }
  if (args.ensuredOk && args.ensuredStatus && args.ensuredStatus !== 'none') {
    return args.ensuredStatus;
  }
  const prev = String(args.previous ?? '');
  if (prev === 'approved' || prev === 'pending' || prev === 'rejected') return prev;
  return 'pending';
}

/** لا نعيد رفع قالب أسطر فشل/رُفض قبل هذه المدة — حتى لا تكلّف كل فتحة شاشة نداءات لميتا. */
const LINE_TEMPLATE_RETRY_MS = 6 * 60 * 60 * 1000;

/**
 * يرفع قوالب أسطر بطاقة الغيار الناقصة فقط. ما له صف معتمد أو قيد المراجعة
 * لا يُلمس (الويب هوك والمزامنة يحدّثانه)، فالمحل الجاهز لا يكلّف أي نداء.
 */
export async function ensureOilCardLineTemplates(
  supabase: SupabaseClient,
  tenantUserId: string,
  now: number = Date.now(),
): Promise<{ submitted: number }> {
  const db = writeClient(supabase);
  const { data: gate } = await db
    .from('tenant_whatsapp_gateways')
    .select('whatsapp_provider, cloud_waba_id')
    .eq('user_id', tenantUserId)
    .maybeSingle();
  const providerId = parseTransportId(gate?.whatsapp_provider);
  if (!isOfficialTemplateTransport(providerId)) return { submitted: 0 };
  if (!String(gate?.cloud_waba_id ?? '').trim()) return { submitted: 0 };

  const { data: rows } = await db
    .from('tenant_whatsapp_templates')
    .select('template_name, status, template_id, updated_at')
    .eq('tenant_user_id', tenantUserId)
    .eq('provider', providerId)
    .eq('template_key', OIL_CARD_LINES_TEMPLATE_KEY);
  const byName = new Map((rows ?? []).map((r) => [String(r.template_name), r]));
  const missing = OIL_CARD_SHAPE_TEMPLATES.filter((spec) => {
    const row = byName.get(spec.name);
    if (!row) return true;
    const status = String(row.status ?? 'none');
    if (status === 'approved') return false;
    if (status === 'pending' && row.template_id) return false;
    const updated = Date.parse(String(row.updated_at ?? '')) || 0;
    return now - updated > LINE_TEMPLATE_RETRY_MS;
  });
  if (missing.length === 0) return { submitted: 0 };
  await ensureDefaultTemplatesForTenant(db, tenantUserId, missing);
  return { submitted: missing.length };
}

export async function ensureDefaultTemplatesForTenant(
  supabase: SupabaseClient,
  tenantUserId: string,
  specs: DefaultTemplateSpec[] = oilChangeDefaultTemplates,
): Promise<{ ok: boolean; detail?: string }> {
  const db = writeClient(supabase);
  const { data: gate } = await db
    .from('tenant_whatsapp_gateways')
    .select('whatsapp_provider, cloud_waba_id')
    .eq('user_id', tenantUserId)
    .maybeSingle();

  const providerId = parseTransportId(gate?.whatsapp_provider);
  if (!isOfficialTemplateTransport(providerId)) {
    return { ok: true, detail: 'skip_non_official' };
  }

  const provider = getWhatsAppProvider(providerId);
  if (!provider?.capabilities.supportsTemplates) {
    return { ok: true, detail: 'templates_unsupported' };
  }

  const wabaId = String(gate?.cloud_waba_id ?? '').trim();
  const { data: existingRows } = await db
    .from('tenant_whatsapp_templates')
    .select('template_name, language, status, template_id, template_key')
    .eq('tenant_user_id', tenantUserId)
    .eq('provider', providerId);
  const previousByName = new Map<string, {
    status: string;
    templateId: string | null;
    templateKey: string | null;
  }>();
  for (const row of existingRows ?? []) {
    previousByName.set(
      `${String(row.template_name)}|${String(row.language ?? '')}`,
      {
        status: String(row.status ?? 'none'),
        templateId: row.template_id ? String(row.template_id) : null,
        templateKey: row.template_key ? String(row.template_key) : null,
      },
    );
  }
  if (!wabaId) {
    for (const spec of specs) {
      await upsertTemplateRow(db, {
        tenantUserId,
        provider: providerId,
        templateKey: spec.key,
        templateName: spec.name,
        language: spec.language,
        category: spec.category,
        status: 'pending',
      });
    }
    return { ok: true, detail: 'waba_pending' };
  }

  for (const spec of specs) {
    const prev = previousByName.get(`${spec.name}|${spec.language}`);
    // معتمد: لا نداء لميتا ولا كتابة (المزامنة والويب هوك يحدّثانه إن تغيّر).
    if (prev?.status === 'approved') continue;
    const ensured = await provider.ensureTemplate({
      tenantUserId,
      wabaId,
      templateName: spec.name,
      language: spec.language,
      category: spec.category,
      bodyText: spec.bodyText,
      exampleBodyParams: spec.exampleBodyParams,
      headerImageExample: spec.headerImage
        ? { bytes: oilCardImageExampleBytes(), mimeType: 'image/png' }
        : undefined,
    });

    const limited = !ensured.ok && isMetaRateLimited(ensured.detail);
    // تحت الإيقاف لا نسأل عن الحالة: نداء آخر يمدد الإيقاف.
    const remote = limited
      ? { ok: false, status: 'unknown' as const, templateId: undefined }
      : await provider.getTemplateStatus({
        tenantUserId,
        wabaId,
        templateName: spec.name,
        language: spec.language,
      });
    const status = nextTemplateStatus({
      previous: prev?.status,
      ensuredOk: ensured.ok,
      ensuredStatus: ensured.status,
      remoteOk: remote.ok,
      remoteStatus: remote.status,
    }) as 'pending' | 'approved' | 'rejected';

    const templateId = ensured.templateId ?? remote.templateId ??
      prev?.templateId ?? null;
    await upsertTemplateRow(db, {
      tenantUserId,
      provider: providerId,
      templateKey: spec.key,
      templateName: spec.name,
      language: spec.language,
      category: spec.category,
      status,
      templateId: templateId ?? undefined,
      lastError: ensured.ok ? null : (ensured.detail ?? null),
      bodyText: spec.bodyText,
    });
    await maybeNotifyTemplateStatus(db, {
      tenantUserId,
      provider: providerId,
      templateKey: spec.key,
      templateName: spec.name,
      language: spec.language,
      previousStatus: prev?.status ?? null,
      nextStatus: status,
      templateId,
      previousHadTemplateId: Boolean(prev?.templateId),
    });
    // باقي القوالب تنتظر: كل نداء تحت الإيقاف يمدده.
    if (limited) return { ok: false, detail: 'meta_rate_limited' };
  }

  return { ok: true };
}

export async function syncTemplateStatusesForTenant(
  supabase: SupabaseClient,
  tenantUserId: string,
): Promise<void> {
  const db = writeClient(supabase);
  const { data: gate } = await db
    .from('tenant_whatsapp_gateways')
    .select('whatsapp_provider, cloud_waba_id')
    .eq('user_id', tenantUserId)
    .maybeSingle();
  const providerId = parseTransportId(gate?.whatsapp_provider);
  if (!isOfficialTemplateTransport(providerId)) return;
  const wabaId = String(gate?.cloud_waba_id ?? '').trim();
  if (!wabaId) return;

  const provider = getWhatsAppProvider(providerId);
  if (!provider) return;

  const { data: rows } = await db
    .from('tenant_whatsapp_templates')
    .select('id, template_name, language, status, template_key, template_id')
    .eq('tenant_user_id', tenantUserId)
    .eq('provider', providerId);

  for (const row of rows ?? []) {
    if (String(row.status) === 'approved') continue;
    // قالب أسطر مرفوض لا يتغيّر بالسؤال؛ ensureOilCardLineTemplates يعيد رفعه بمهلة.
    if (
      String(row.template_key) === OIL_CARD_LINES_TEMPLATE_KEY &&
      String(row.status) === 'rejected'
    ) continue;
    const remote = await provider.getTemplateStatus({
      tenantUserId,
      wabaId,
      templateName: String(row.template_name),
      language: String(row.language ?? 'ar'),
    });
    if (!remote.ok) continue;
    if (remote.status === 'unknown' || remote.status === 'none') continue;
    const previous = String(row.status ?? 'none');
    if (previous === remote.status && (row.template_id || !remote.templateId)) {
      continue;
    }
    await db
      .from('tenant_whatsapp_templates')
      .update({
        status: remote.status,
        template_id: remote.templateId ?? row.template_id ?? null,
        updated_at: new Date().toISOString(),
      })
      .eq('id', row.id);
    await maybeNotifyTemplateStatus(db, {
      tenantUserId,
      provider: providerId,
      templateKey: row.template_key ? String(row.template_key) : null,
      templateName: String(row.template_name),
      language: String(row.language ?? 'ar'),
      previousStatus: previous,
      nextStatus: remote.status,
      templateId: remote.templateId ?? (row.template_id ? String(row.template_id) : null),
      previousHadTemplateId: Boolean(row.template_id),
    });
  }
}

async function upsertTemplateRow(
  supabase: SupabaseClient,
  args: {
    tenantUserId: string;
    provider: string;
    templateKey: string;
    templateName: string;
    language: string;
    category: string;
    status: string;
    templateId?: string;
    lastError?: string | null;
    bodyText?: string;
  },
): Promise<void> {
  const now = new Date().toISOString();
  await supabase.from('tenant_whatsapp_templates').upsert(
    {
      ...(args.bodyText ? { body_text: args.bodyText } : {}),
      tenant_user_id: args.tenantUserId,
      provider: args.provider,
      template_key: args.templateKey,
      template_name: args.templateName,
      language: args.language,
      category: args.category,
      status: args.status,
      template_id: args.templateId ?? null,
      last_error: args.lastError ?? null,
      updated_at: now,
    },
    { onConflict: 'tenant_user_id,provider,template_name,language' },
  );
}
