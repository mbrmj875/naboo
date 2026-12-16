/**
 * قناة واتساب داخل NotificationDispatcher.
 */

import type { SupabaseClient } from 'https://esm.sh/@supabase/supabase-js@2.49.1';
import type {
  NotificationDispatchResult,
  NotificationRequest,
} from '../notification_request.ts';
import { getWhatsAppProvider, parseTransportId } from '../../providers/registry.ts';
import { resolveTemplateSpecs } from '../../lifecycle/default_template_registry.ts';
import { loadFollowupTemplateSpec } from '../../lifecycle/followup_template.ts';
import { chooseCustomText } from '../../lifecycle/custom_text.ts';
import { computeReadyState } from '../../lifecycle/ready_state.ts';
import { TemplateKey } from '../notification_request.ts';
import type { DefaultTemplateSpec } from '../../lifecycle/default_template_registry.ts';
import {
  buildOilCardLines,
  fitOilCardLines,
  hasOilCardLines,
  loadApprovedOilCardLineTemplates,
  loadOilCardHiddenFields,
  oilCardLineTemplate,
  oilCardSlotKey,
} from '../../lifecycle/oil_card_lines.ts';
import {
  chooseOilCardImage,
  loadOilCardClassic,
  type OilCardImage,
  OIL_CARD_IMAGE_PARAM,
  oilCardImageTemplate,
  removeOilCardImage,
  validOilCardImagePath,
} from '../../lifecycle/oil_card_image.ts';

/**
 * قالب الأسطر بعدد ما حدث في الزيارة، إن كان معتمداً لهذا المحل. غير معتمد
 * (أو لا أسطر) → null، فتبقى البطاقة على قالبها القديم كما كانت.
 */
export async function chooseOilCardLineTemplate(
  supabase: SupabaseClient,
  tenantUserId: string,
  provider: string,
  source: Record<string, string>,
): Promise<{ spec: DefaultTemplateSpec; variables: Record<string, string> } | null> {
  try {
    const hidden = await loadOilCardHiddenFields(supabase, tenantUserId);
    const customer = paramAt(source, 'customer', 0);
    const shop = paramAt(source, 'shop', 1);
    const lines = fitOilCardLines(buildOilCardLines(source, hidden), customer, shop);
    if (lines.length === 0) return null;
    const spec = oilCardLineTemplate(lines.length);
    const approved = await loadApprovedOilCardLineTemplates(
      supabase,
      tenantUserId,
      provider,
    );
    if (!approved.has(spec.name)) return null;
    const variables: Record<string, string> = { ...source };
    lines.forEach((line, i) => {
      variables[oilCardSlotKey(i + 1)] = line;
    });
    return { spec, variables };
  } catch (e) {
    console.warn('oil card lines choice', String(e).slice(0, 160));
    return null;
  }
}

/** ميتا ترفض معاملاً فارغاً، فالحقل الغائب يصبح شرطة. */
function paramAt(
  variables: Record<string, string>,
  key: string,
  index: number,
): string {
  const raw = variables[key] ?? variables[String(index + 1)] ?? '';
  const value = String(raw).trim();
  return value || '-';
}

/** تعذّر رفع صورة الرأس لواتساب — البطاقة تذهب بالأسطر بدلها. */
function headerImageFailed(detail?: string): boolean {
  return (detail ?? '').startsWith('header_image_upload_failed');
}

/**
 * القالب غير موجود على WABA المحل، أو عدد معاملاته مختلف، أو أوقفته ميتا أو
 * عطّلته بعد الموافقة (132015/132016) — جرّب البديل، فلا يوقف قالبٌ سحبت ميتا
 * موافقته الإرسالَ.
 */
export function templateMismatch(detail?: string): boolean {
  const d = (detail ?? '').toLowerCase();
  if (!d) return false;
  return d.includes('132000') ||
    d.includes('132001') ||
    d.includes('132012') ||
    d.includes('132015') ||
    d.includes('132016') ||
    d.includes('template is paused') ||
    d.includes('template is disabled') ||
    d.includes('does not exist') ||
    d.includes('not exist') ||
    d.includes('template not found') ||
    d.includes('number of parameters');
}

export async function dispatchWhatsappChannel(
  supabase: SupabaseClient,
  request: NotificationRequest,
): Promise<NotificationDispatchResult & { retryable?: boolean }> {
  // تذكير الدين لا ينتظر قالب بطاقة الغيار (محل غير غيار لا يملكه).
  const ready = await computeReadyState(
    supabase,
    request.tenantUserId,
    request.templateKey === TemplateKey.debtReminder
      ? [TemplateKey.debtReminder]
      : undefined,
  );
  if (ready.readyState !== 'ready') {
    return {
      ok: false,
      channel: 'whatsapp',
      detail: `not_ready:${ready.readyState}`,
      readyState: ready.readyState,
      retryable: false,
    };
  }

  const { data: gate } = await supabase
    .from('tenant_whatsapp_gateways')
    .select(
      'whatsapp_provider, whatsapp_phone, ycloud_from_phone, cloud_phone_number_id',
    )
    .eq('user_id', request.tenantUserId)
    .maybeSingle();

  const transportId = parseTransportId(gate?.whatsapp_provider);
  const provider = getWhatsAppProvider(transportId);

  // الجسر غير الرسمي: يُعالَج في index.ts send_text حالياً
  if (!provider) {
    return {
      ok: false,
      channel: 'whatsapp',
      detail: `transport_not_in_dispatcher:${transportId}`,
      retryable: false,
    };
  }

  const to = (request.recipient.phone ?? '').trim();
  if (!to) {
    return {
      ok: false,
      channel: 'whatsapp',
      detail: 'missing_recipient_phone',
      retryable: false,
    };
  }

  const from = String(
    gate?.ycloud_from_phone ?? gate?.whatsapp_phone ?? '',
  ).trim();
  const phoneNumberId = String(gate?.cloud_phone_number_id ?? '').trim();

  if (provider.capabilities.supportsTemplates) {
    if (!from && !phoneNumberId) {
      return {
        ok: false,
        channel: 'whatsapp',
        detail: 'missing_from_phone',
        retryable: false,
      };
    }

    let specs = resolveTemplateSpecs(request.templateKey);
    let variables = request.variables;
    // محل ثبّت القالبين القديمين (oil_card_lines_ar ثم oil_change_card_ar)
    // أساساً: لا أسطر ولا صورة ولا نص مخصص قبلهما.
    const classic = request.templateKey === TemplateKey.oilChangeCard &&
      await loadOilCardClassic(supabase, request.tenantUserId);
    if (
      !classic &&
      request.templateKey === TemplateKey.oilChangeCard &&
      hasOilCardLines(request.variables)
    ) {
      const lineChoice = await chooseOilCardLineTemplate(
        supabase,
        request.tenantUserId,
        transportId,
        request.variables,
      );
      if (lineChoice) {
        specs = [lineChoice.spec, ...specs];
        variables = lineChoice.variables;
      }
    }
    // قالب المحل الذي اختاره المالك (بعد موافقة ميتا) قبل الجاهز، ويغلب وضع
    // الصورة لأن المالك اختاره صراحة. لا اختيار = الجاهز كما هو (§10 في الخطة).
    let customChosen = false;
    if (
      (request.templateKey === TemplateKey.oilChangeCard && !classic) ||
      request.templateKey === TemplateKey.debtReminder ||
      request.templateKey === TemplateKey.oilChangeFollowup
    ) {
      const custom = await chooseCustomText(
        supabase,
        request.tenantUserId,
        transportId,
        request.templateKey === TemplateKey.debtReminder
          ? 'debt'
          : request.templateKey === TemplateKey.oilChangeFollowup
          ? 'followup'
          : 'oil_card',
        variables,
      );
      if (custom) {
        customChosen = true;
        specs = [custom.spec, ...specs];
        variables = { ...variables, ...custom.variables };
      }
    }
    // وضع الصورة: قبل الأسطر. غير معتمد أو لا صورة → تبقى الأسطر أولاً.
    let headerImage: OilCardImage | null = null;
    if (request.templateKey === TemplateKey.oilChangeCard && !customChosen && !classic) {
      headerImage = await chooseOilCardImage(
        supabase,
        request.tenantUserId,
        transportId,
        request.variables,
      );
      if (headerImage) specs = [oilCardImageTemplate, ...specs];
    }
    if (request.templateKey === TemplateKey.oilChangeFollowup) {
      // المختار أولاً، ثم قالب التذكير القديم oil_fu_… كما كان.
      const follow = await loadFollowupTemplateSpec(supabase, request.tenantUserId);
      const chosen = customChosen ? [specs[0]] : [];
      specs = [...chosen, ...(follow && follow.name !== chosen[0]?.name ? [follow] : [])];
    }
    let last: NotificationDispatchResult & { retryable?: boolean } = {
      ok: false,
      channel: 'whatsapp',
      detail: 'no_template_spec',
      retryable: false,
    };

    for (const spec of specs) {
      const image = spec.headerImage ? headerImage : null;
      if (spec.headerImage && !image) continue;
      const sent = await provider.sendTemplate({
        tenantUserId: request.tenantUserId,
        fromPhoneE164: from || phoneNumberId,
        toPhoneE164: to,
        templateName: spec.name,
        language: spec.language,
        bodyParameters: spec.paramKeys.map((key, i) =>
          paramAt(variables, key, i)
        ),
        phoneNumberId: phoneNumberId || undefined,
        headerImage: image
          ? {
            bytes: image.bytes,
            mimeType: image.mimeType,
            filename: image.path.split('/').pop() ?? 'oil_card.png',
          }
          : undefined,
      });
      last = {
        ok: sent.ok,
        channel: 'whatsapp',
        providerMessageId: sent.providerMessageId,
        detail: sent.detail,
        retryable: sent.retryable,
        readyState: 'ready',
        errorCode: sent.errorCode,
        httpStatus: sent.httpStatus,
      };
      const fallThrough = templateMismatch(sent.detail) ||
        (image != null && headerImageFailed(sent.detail));
      if (sent.ok || !fallThrough) break;
      console.warn(`template ${spec.name} unusable: ${sent.detail}`);
    }

    // الصورة صارت عند واتساب (أو لن تُعاد المحاولة) — لا نبقي نسختنا.
    if (headerImage && (last.ok || !last.retryable)) {
      await removeOilCardImage(supabase, headerImage.path);
    } else if (!headerImage && request.templateKey === TemplateKey.oilChangeCard) {
      // صورة لم تُستعمل (قالبها غير معتمد بعد، أو وضع النص) — لا تبقى يتيمة.
      const unused = validOilCardImagePath(
        request.tenantUserId,
        request.variables[OIL_CARD_IMAGE_PARAM],
      );
      if (unused) await removeOilCardImage(supabase, unused);
    }
    return last;
  }

  const body = request.variables['body'] ??
    [
      request.variables['customer'],
      request.variables['shop'],
      request.variables['details'],
    ].filter(Boolean).join('\n');

  const sent = await provider.sendText({
    tenantUserId: request.tenantUserId,
    fromPhoneE164: from || undefined,
    toPhoneE164: to,
    body,
    phoneNumberId: phoneNumberId || undefined,
  });
  return {
    ok: sent.ok,
    channel: 'whatsapp',
    providerMessageId: sent.providerMessageId,
    detail: sent.detail,
    retryable: sent.retryable,
    readyState: 'ready',
  };
}
