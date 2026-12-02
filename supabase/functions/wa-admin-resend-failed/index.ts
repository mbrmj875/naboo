/**
 * إعادة إرسال بطاقات غيار فاشلة لمحل من السيرفر (أمر مدير).
 * المصادقة: Bearer = cron_bearer في ops_edge_cron_config.
 * كل بطاقة تُخصم من محفظة المحل وتمر بنفس مسار البوابة (notifyOilChangeCard).
 * المفتاح ثابت لكل سجل أصلي، فإعادة الاستدعاء لا تخصم ولا ترسل مرتين.
 *
 * أداة طوارئ: لا تبقى منشورة. تُنشر عند الحاجة وتُحذف بعدها.
 * طريقة الاستعمال في docs/specs/wa_admin_resend_failed_runbook_ar.md
 */
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2.49.1';
import { notifyOilChangeCard } from '../whatsapp-gateway/notifications/notifiers/oil_change_card_notifier.ts';
import {
  claimSendLogRow,
  debitWalletForSend,
  gateProviderSendAfterWallet,
} from '../whatsapp-gateway/wallet.ts';

Deno.serve(async (req) => {
  if (req.method !== 'POST') {
    return Response.json({ ok: false }, { status: 405 });
  }
  const db = createClient(
    Deno.env.get('SUPABASE_URL')!,
    Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!,
    { auth: { persistSession: false, autoRefreshToken: false } },
  );

  const bearer = req.headers.get('authorization')?.replace(/^Bearer\s+/i, '')
    .trim() ?? '';
  const { data: cfg } = await db.from('ops_edge_cron_config').select('value')
    .eq('key', 'cron_bearer').maybeSingle();
  const expected = String(cfg?.value ?? '').trim();
  if (!expected || bearer !== expected) {
    return Response.json({ ok: false, error: 'unauthorized' }, { status: 401 });
  }

  const body = await req.json().catch(() => ({}));
  const tenantUserId = String(body?.tenant_user_id ?? '').trim();
  const logIds = Array.isArray(body?.log_ids)
    ? (body.log_ids as unknown[]).map((v) => String(v).trim()).filter(Boolean)
    : [];
  if (!tenantUserId || logIds.length === 0 || logIds.length > 60) {
    return Response.json({ ok: false, error: 'bad_request' }, { status: 400 });
  }

  const { data: gw } = await db.from('tenant_whatsapp_gateways')
    .select('whatsapp_provider').eq('user_id', tenantUserId).maybeSingle();
  const provider = String(gw?.whatsapp_provider ?? 'cloud_api');

  const results: Array<Record<string, unknown>> = [];
  for (const logId of logIds) {
    const { data: row } = await db.from('whatsapp_message_logs')
      .select('id, status, to_phone, order_ref, employee_name, body, card_payload, template_key')
      .eq('id', logId).eq('tenant_user_id', tenantUserId).maybeSingle();
    if (!row || row.template_key !== 'oil_change_card' || !row.to_phone) {
      results.push({ logId, ok: false, detail: 'not_found' });
      continue;
    }
    if (row.status !== 'failed') {
      results.push({ logId, ok: true, detail: `already_${row.status}` });
      continue;
    }

    const params: Record<string, string> = {};
    for (const [k, v] of Object.entries((row.card_payload ?? {}) as Record<string, unknown>)) {
      const t = String(v ?? '').trim();
      if (t) params[k] = t;
    }
    const phone = String(row.to_phone);
    const orderPart = String(row.order_ref ?? '').trim() || phone;
    const idem = `oil_card:${tenantUserId}:${orderPart}:resend:admin-${logId}`;

    const wallet = await debitWalletForSend(db, {
      tenantUserId,
      idempotencyKey: idem,
      provider,
      sendKind: 'oil_change_card',
    });
    if (!wallet.ok) {
      results.push({ logId, phone, ok: false, detail: wallet.error ?? 'wallet' });
      continue;
    }
    const walletGate = await gateProviderSendAfterWallet(db, {
      tenantUserId,
      idempotencyKey: idem,
      wallet,
    });
    if (walletGate.action !== 'send') {
      results.push({ logId, phone, ok: walletGate.action === 'idempotent_hit', detail: walletGate.action });
      continue;
    }
    const claim = await claimSendLogRow(db, {
      tenantUserId,
      idempotencyKey: idem,
      toPhone: phone,
      provider,
      templateKey: 'oil_change_card',
      orderRef: row.order_ref ?? null,
      employeeName: row.employee_name ?? null,
      body: row.body ?? null,
    });
    if (claim.action !== 'send') {
      results.push({ logId, phone, ok: claim.action === 'idempotent_hit', detail: claim.action });
      continue;
    }

    const sent = await notifyOilChangeCard(db, {
      tenantUserId,
      customerPhone: phone,
      customerName: params.customer ?? '',
      shopName: params.shop ?? '',
      detailsBlock: String(row.body ?? params.details ?? ''),
      orderId: row.order_ref ?? null,
      employeeName: row.employee_name ?? null,
      templateParams: params,
      resend: true,
      idempotencyKey: idem,
      originalLogId: logId,
    });

    // لا نسوّي السجل الأصلي هنا: قبول Meta الأول لا يعني التسليم، فقد يعود
    // 131042 بعد ثوانٍ عبر الـ webhook. التسوية بعد تأكد التسليم فقط.
    results.push({
      logId,
      phone,
      ok: sent.ok,
      detail: sent.detail ?? null,
      providerMessageId: sent.providerMessageId ?? null,
    });
    await new Promise((r) => setTimeout(r, 400));
  }

  return Response.json({
    ok: results.every((r) => r.ok === true),
    sent: results.filter((r) => r.ok === true && !String(r.detail ?? '').startsWith('already_')).length,
    failed: results.filter((r) => r.ok !== true).length,
    results,
  });
});
