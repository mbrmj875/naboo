/**
 * cron (كل دقيقة): إرسال الرسائل الجماعية (الحملات) من رقم المحل الخاص.
 *
 * الطابور والقواعد كلها في القاعدة (migrations/20261210_wa_campaigns.sql):
 *   wa_campaign_claim_batch  — دفعة صغيرة لكل حملة، 10:00–21:00 بغداد، بعد حذف من أوقف
 *                              وبقدر الرصيد (وحدتان للرسالة)، ويعيد ما علق 15 دقيقة.
 *   wa_campaign_mark         — نتيجة كل رسالة؛ مشكلة دفع ميتا / الرصيد / إيقاف الحساب
 *                              توقف الحملة مؤقتاً.
 *   wa_campaign_charge_extra — الوحدة الثانية بعد قبول ميتا.
 *   wa_campaign_settle_extra — إعادة الوحدة الثانية لما فشل بعد القبول.
 *
 * هذه الدالة لا تقرر شيئاً من ذلك: تأخذ الدفعة وترسل وتسجّل فقط.
 * مفتاح الرسالة (send_key) ثابت: يمنع الخصم المزدوج والإرسال المزدوج.
 */

import { createClient, type SupabaseClient } from 'https://esm.sh/@supabase/supabase-js@2.49.1';
import { claimSendLogRow, debitWalletForSend } from '../whatsapp-gateway/wallet.ts';
import { classifyFailure } from '../whatsapp-gateway/failure_policy.ts';
import { codeFromGatewayDetail, formatWaLogError } from '../whatsapp-gateway/wa_log_error.ts';
import { applySendBlock } from '../whatsapp-gateway/send_block.ts';
import { getWhatsAppProvider, parseTransportId } from '../whatsapp-gateway/providers/registry.ts';
import { computeReadyState } from '../whatsapp-gateway/lifecycle/ready_state.ts';
import { resolveShopNameForCard } from '../whatsapp-gateway/notifications/resolve_shop_name.ts';
import {
  campaignParamValues,
  compileCampaignTemplate,
  refreshCampaignTemplateStatuses,
} from '../whatsapp-gateway/lifecycle/campaign_template.ts';
import { renderCampaignBody } from './render.ts';

export const CAMPAIGN_TEMPLATE_KEY = 'marketing_campaign';
const PER_CAMPAIGN = 20;

type Claimed = {
  recipient_id: string;
  campaign_id: string;
  tenant_user_id: string;
  phone: string;
  customer_name: string | null;
  car: string | null;
  send_key: string;
  template_meta_name: string;
  template_body_ar: string;
  params: Record<string, unknown> | null;
};

type Gate = {
  ok: boolean;
  reason?: string;
  providerId?: string;
  from?: string;
  phoneNumberId?: string;
  shop?: string;
};

function cronAuthorized(req: Request): boolean {
  const secret = Deno.env.get('CRON_SECRET')?.trim() ||
    Deno.env.get('WHATSAPP_OPS_ANALYST_SECRET')?.trim() ||
    '';
  if (!secret) return false;
  const auth = req.headers.get('Authorization')?.replace(/^Bearer\s+/i, '') ??
    req.headers.get('x-cron-secret') ??
    '';
  return auth === secret;
}

/** جاهزية المحل مرة واحدة لكل تشغيل. */
async function tenantGate(db: SupabaseClient, tenant: string): Promise<Gate> {
  const ready = await computeReadyState(db, tenant, []);
  if (ready.readyState !== 'ready' || !ready.connected) {
    return { ok: false, reason: 'gateway_disconnected' };
  }
  const { data: gate } = await db
    .from('tenant_whatsapp_gateways')
    .select('whatsapp_provider, whatsapp_phone, ycloud_from_phone, cloud_phone_number_id')
    .eq('user_id', tenant)
    .maybeSingle();
  const providerId = parseTransportId(gate?.whatsapp_provider);
  if (providerId !== 'cloud_api') return { ok: false, reason: 'shared_number' };
  const phoneNumberId = String(gate?.cloud_phone_number_id ?? '').trim();
  const from = String(gate?.ycloud_from_phone ?? gate?.whatsapp_phone ?? '').trim();
  if (!phoneNumberId && !from) return { ok: false, reason: 'missing_from_phone' };
  const shop = await resolveShopNameForCard(db, { tenantUserId: tenant, shopName: '' });
  return { ok: true, providerId, from, phoneNumberId, shop };
}

/** يرجع المستلم للطابور بلا احتساب محاولة (توقف الحملة لا يُفشل رسائلها). */
async function holdRecipient(db: SupabaseClient, r: Claimed, campaignReason: string) {
  await db.rpc('wa_campaign_hold', {
    p_recipient_id: r.recipient_id,
    p_reason: campaignReason,
  });
}

async function writeLogResult(
  db: SupabaseClient,
  r: Claimed,
  args: {
    ok: boolean;
    providerId: string;
    providerMessageId?: string;
    detail?: string;
    errorCode?: number | string;
    httpStatus?: number;
    reasonCode?: string;
    payload: Record<string, string>;
    body: string;
  },
): Promise<string | null> {
  const errorJson = args.ok ? null : formatWaLogError({
    source: 'gateway',
    code: args.errorCode != null ? String(args.errorCode) : codeFromGatewayDetail(args.detail),
    title: '',
    message: args.detail ?? '',
    reasonCode: args.reasonCode,
  });
  const { data } = await db
    .from('whatsapp_message_logs')
    .update({
      status: args.ok ? 'sent' : 'failed',
      provider_message_id: args.providerMessageId ?? null,
      error: errorJson,
      body: args.body,
      card_payload: args.payload,
    })
    .eq('tenant_user_id', r.tenant_user_id)
    .eq('idempotency_key', r.send_key)
    .select('id')
    .maybeSingle();
  return data?.id ? String(data.id) : null;
}

async function sendOne(db: SupabaseClient, r: Claimed, gate: Gate): Promise<'sent' | 'failed' | 'held' | 'retry'> {
  const providerId = gate.providerId!;
  const provider = getWhatsAppProvider(providerId as never);
  if (!provider) {
    await holdRecipient(db, r, 'gateway_disconnected');
    return 'held';
  }

  const params = (r.params ?? {}) as Record<string, unknown>;
  const values = {
    customer: r.customer_name ?? '',
    shop: String(params.shop ?? '').trim() || gate.shop || '',
    car: r.car ?? '',
    offer: String(params.offer ?? ''),
  };
  const compiled = compileCampaignTemplate(r.template_body_ar);
  const bodyParameters = campaignParamValues(compiled, values);
  const body = renderCampaignBody(r.template_body_ar, values);
  const payload: Record<string, string> = {
    customer: values.customer,
    car: values.car,
    shop: values.shop,
    campaign_id: r.campaign_id,
  };

  // الوحدة الأولى (نفس مفتاح الرسالة → لا خصم مرتين).
  const wallet = await debitWalletForSend(db, {
    tenantUserId: r.tenant_user_id,
    idempotencyKey: r.send_key,
    provider: providerId,
    sendKind: CAMPAIGN_TEMPLATE_KEY,
  });
  if (!wallet.ok) {
    const err = String(wallet.error ?? 'insufficient_balance');
    await holdRecipient(
      db,
      r,
      err.startsWith('send_blocked') ? 'send_blocked' : 'insufficient_balance',
    );
    return 'held';
  }

  const claim = await claimSendLogRow(db, {
    tenantUserId: r.tenant_user_id,
    idempotencyKey: r.send_key,
    toPhone: r.phone,
    provider: providerId,
    templateKey: CAMPAIGN_TEMPLATE_KEY,
    body,
  });
  if (claim.action !== 'send') {
    // أُرسلت من قبل (أو تُرسل الآن من تشغيل آخر) — لا نرسلها ثانية.
    const { data: log } = await db
      .from('whatsapp_message_logs')
      .select('id, status')
      .eq('tenant_user_id', r.tenant_user_id)
      .eq('idempotency_key', r.send_key)
      .maybeSingle();
    if (claim.action === 'idempotent_hit') {
      await db.rpc('wa_campaign_mark', {
        p_recipient_id: r.recipient_id,
        p_status: 'sent',
        p_log_id: log?.id ?? null,
        p_error: null,
      });
      await db.rpc('wa_campaign_charge_extra', { p_recipient_id: r.recipient_id });
      return 'sent';
    }
    // يُرسل الآن من تشغيل آخر: يبقى «sending» ويعيده الحجز بعد 15 دقيقة إن علق.
    return 'held';
  }

  const sent = await provider.sendTemplate({
    tenantUserId: r.tenant_user_id,
    fromPhoneE164: gate.from || gate.phoneNumberId!,
    toPhoneE164: r.phone,
    templateName: r.template_meta_name,
    language: 'ar',
    bodyParameters,
    phoneNumberId: gate.phoneNumberId || undefined,
  });

  if (sent.ok) {
    const logId = await writeLogResult(db, r, {
      ok: true,
      providerId,
      providerMessageId: sent.providerMessageId,
      payload,
      body,
    });
    await db.rpc('wa_campaign_mark', {
      p_recipient_id: r.recipient_id,
      p_status: 'sent',
      p_log_id: logId,
      p_error: null,
    });
    await db.rpc('wa_campaign_charge_extra', { p_recipient_id: r.recipient_id });
    return 'sent';
  }

  const decision = classifyFailure({
    errorCode: sent.errorCode,
    detail: sent.detail,
    httpStatus: sent.httpStatus,
    isSharedSender: false,
  });
  await applySendBlock(db, r.tenant_user_id, decision, {
    provider: providerId,
    templateKey: CAMPAIGN_TEMPLATE_KEY,
  });
  const logId = await writeLogResult(db, r, {
    ok: false,
    providerId,
    detail: sent.detail,
    errorCode: sent.errorCode,
    httpStatus: sent.httpStatus,
    reasonCode: decision.reasonCode,
    payload,
    body,
  });
  const code = String(sent.errorCode ?? codeFromGatewayDetail(sent.detail) ?? '');
  const errText = [code, decision.reasonCode, (sent.detail ?? '').slice(0, 120)]
    .filter(Boolean)
    .join(' ');
  // خلل مؤقت → يعود للطابور (حتى 3 محاولات)؛ وإلا فشل نهائي لهذا الرقم.
  const retry = decision.autoRetry;
  await db.rpc('wa_campaign_mark', {
    p_recipient_id: r.recipient_id,
    p_status: retry ? 'retry' : 'failed',
    p_log_id: logId,
    p_error: errText || 'send_failed',
  });
  return retry ? 'retry' : 'failed';
}

Deno.serve(async (req) => {
  if (req.method !== 'POST' && req.method !== 'GET') {
    return new Response('method not allowed', { status: 405 });
  }
  if (!cronAuthorized(req)) {
    return Response.json({ ok: false, error: 'unauthorized' }, { status: 401 });
  }
  const url = Deno.env.get('SUPABASE_URL') ?? '';
  const key = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') ?? '';
  if (!url || !key) {
    return Response.json({ ok: false, error: 'missing_env' }, { status: 500 });
  }
  const db = createClient(url, key, { auth: { persistSession: false } });

  // 1) قوالب تنتظر موافقة ميتا: حالتها كل تشغيل (المحلات التي لها قالب معلّق فقط).
  let templatesChanged = 0;
  try {
    const { data: pending } = await db
      .from('wa_campaign_templates')
      .select('tenant_user_id')
      .eq('status', 'pending')
      .is('archived_at', null)
      .limit(200);
    const tenants = [...new Set((pending ?? []).map((p) => String(p.tenant_user_id)))];
    for (const t of tenants.slice(0, 20)) {
      const res = await refreshCampaignTemplateStatuses(db, t);
      templatesChanged += res.changed;
    }
  } catch (e) {
    console.warn('campaign template refresh failed', String(e).slice(0, 160));
  }

  // 2) الدفعة.
  const { data: batch, error } = await db.rpc('wa_campaign_claim_batch', {
    p_per_campaign: PER_CAMPAIGN,
  });
  if (error) {
    console.error('campaign claim failed', error);
    return Response.json({ ok: false, error: error.message }, { status: 500 });
  }

  const gates = new Map<string, Gate>();
  const counts = { sent: 0, failed: 0, held: 0, retry: 0 };
  for (const raw of (batch ?? []) as Claimed[]) {
    let gate = gates.get(raw.tenant_user_id);
    if (!gate) {
      gate = await tenantGate(db, raw.tenant_user_id);
      gates.set(raw.tenant_user_id, gate);
    }
    if (!gate.ok) {
      await holdRecipient(db, raw, gate.reason ?? 'gateway_disconnected');
      counts.held++;
      continue;
    }
    try {
      counts[await sendOne(db, raw, gate)]++;
    } catch (e) {
      console.error('campaign send crashed', raw.recipient_id, String(e).slice(0, 200));
      // يبقى «sending» فيعيده الحجز بعد 15 دقيقة؛ المفتاح الثابت يمنع التكرار.
      counts.retry++;
    }
  }

  // 3) الوحدة الثانية لما فشل بعد قبول ميتا.
  let refunded = 0;
  try {
    const { data } = await db.rpc('wa_campaign_settle_extra');
    refunded = Number(data ?? 0);
  } catch (e) {
    console.warn('campaign settle failed', String(e).slice(0, 160));
  }

  return Response.json({
    ok: true,
    claimed: (batch ?? []).length,
    ...counts,
    refunded,
    templates_changed: templatesChanged,
  });
});
