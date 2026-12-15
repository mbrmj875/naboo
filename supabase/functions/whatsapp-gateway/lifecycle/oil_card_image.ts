/**
 * وضع الصورة لبطاقة الغيار — المرحلة 3 من docs/specs/oil_card_whatsapp_shape_plan_ar.md.
 *
 * التطبيق يرسم إيصال الغيار بتصميم المحل صورةً ويرفعها إلى مخزن خاص، ثم يرسل
 * مسارها في `image_path`. هنا: نتحقق أن المسار للمحل نفسه، وأن المحل على وضع
 * الصورة، وأن قالب `oil_card_image_ar` معتمد له، ثم نحمّل الصورة لترسلها
 * القناة رأساً للقالب. أي نقص → null، فتذهب البطاقة بقالب الأسطر كما كانت.
 */

import type { SupabaseClient } from "https://esm.sh/@supabase/supabase-js@2.49.1";
import { TemplateKey } from "../notifications/notification_request.ts";
import type { DefaultTemplateSpec } from "./default_template_registry.ts";
import { OIL_CARD_IMAGE_EXAMPLE_PNG_B64 } from "./oil_card_image_example.ts";
import { writeClient } from "../admin_client.ts";

export const OIL_CARD_IMAGE_BUCKET = "whatsapp-oil-card-images";
export const OIL_CARD_IMAGE_PARAM = "image_path";
export const OIL_CARD_IMAGE_TEMPLATE_NAME = "oil_card_image_ar";

/** ميتا تقبل صورة رأس حتى 5 ميغابايت؛ إيصالنا عادة أقل من 100 كيلوبايت. */
const MAX_IMAGE_BYTES = 4 * 1024 * 1024;

const RATING_ASK = "⭐ تقييمكم يهمّنا:\n" +
  "ردّوا برقم من *1 إلى 10* لجودة العمل (مثال: 9)\n" +
  "أو اكتبوا ملاحظة قصيرة عن الخدمة — ردّكم يصل مباشرة للمحل 💬";

/** قالب واحد يغطي كل الزيارات: التفاصيل كلها في الصورة. */
export const oilCardImageTemplate: DefaultTemplateSpec = {
  // نفس مفتاح قوالب الأسطر: يُرفع معها، ولا بريد للمحل عنه.
  key: TemplateKey.oilCardLines,
  name: OIL_CARD_IMAGE_TEMPLATE_NAME,
  language: "ar",
  category: "utility",
  headerImage: true,
  bodyText: "مرحباً {{1}}،\n" +
    "شكراً لزيارتكم *{{2}}* 🙏\n\n" +
    "تفاصيل زيارتكم في الصورة المرفقة.\n\n" +
    "نراكم عند موعد الصيانة القادمة ✨\n\n" +
    RATING_ASK,
  paramKeys: ["customer", "shop"],
  exampleBodyParams: ["أحمد", "مركز البصرة لتبديل الزيوت"],
};

export function oilCardImageExampleBytes(): Uint8Array {
  const bin = atob(OIL_CARD_IMAGE_EXAMPLE_PNG_B64);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

/**
 * المسار مقبول فقط داخل مجلد المحل نفسه وباسم بسيط — فلا يقرأ محل صورة غيره
 * ولا يخرج من مجلده.
 */
export function validOilCardImagePath(
  tenantUserId: string,
  raw: unknown,
): string | null {
  const path = String(raw ?? "").trim();
  if (!path || !tenantUserId) return null;
  const prefix = `${tenantUserId}/`;
  if (!path.startsWith(prefix)) return null;
  const name = path.slice(prefix.length);
  if (!/^[A-Za-z0-9_-]{1,80}\.(png|jpg|jpeg)$/.test(name)) return null;
  return path;
}

export function oilCardImageMime(path: string): string {
  return /\.jpe?g$/i.test(path) ? "image/jpeg" : "image/png";
}

/** وضع المحل: `image` افتراضياً لمن لا صف له. */
export async function loadOilCardMode(
  supabase: SupabaseClient,
  tenantUserId: string,
): Promise<"image" | "text"> {
  const { data } = await supabase
    .from("wa_oil_card_settings")
    .select("mode")
    .eq("tenant_user_id", tenantUserId)
    .maybeSingle();
  return data?.mode === "text" ? "text" : "image";
}

/** المحل ثبّت قالبي البطاقة القديمين أساساً (wa_oil_card_settings.classic_card). */
export async function loadOilCardClassic(
  supabase: SupabaseClient,
  tenantUserId: string,
): Promise<boolean> {
  try {
    const { data } = await supabase
      .from("wa_oil_card_settings")
      .select("classic_card")
      .eq("tenant_user_id", tenantUserId)
      .maybeSingle();
    return data?.classic_card === true;
  } catch {
    return false;
  }
}

export async function isOilCardImageTemplateApproved(
  supabase: SupabaseClient,
  tenantUserId: string,
  provider: string,
): Promise<boolean> {
  const { data } = await supabase
    .from("tenant_whatsapp_templates")
    .select("status")
    .eq("tenant_user_id", tenantUserId)
    .eq("provider", provider)
    .eq("template_name", OIL_CARD_IMAGE_TEMPLATE_NAME)
    .eq("status", "approved")
    .limit(1);
  return (data ?? []).length > 0;
}

export type OilCardImage = {
  path: string;
  bytes: Uint8Array;
  mimeType: string;
};

/**
 * صورة البطاقة جاهزة للإرسال، أو null (لا صورة، وضع النص، قالب غير معتمد،
 * أو تعذّر التحميل) فتسقط القناة لقالب الأسطر.
 */
export async function chooseOilCardImage(
  supabase: SupabaseClient,
  tenantUserId: string,
  provider: string,
  variables: Record<string, string>,
): Promise<OilCardImage | null> {
  try {
    const path = validOilCardImagePath(
      tenantUserId,
      variables[OIL_CARD_IMAGE_PARAM],
    );
    if (!path) return null;
    if (await loadOilCardMode(supabase, tenantUserId) !== "image") return null;
    if (
      !await isOilCardImageTemplateApproved(supabase, tenantUserId, provider)
    ) {
      return null;
    }
    // المخزن خاص: القراءة بمفتاح الخدمة، والمسار محصور بمجلد المحل أعلاه.
    const { data, error } = await writeClient(supabase).storage
      .from(OIL_CARD_IMAGE_BUCKET)
      .download(path);
    if (error || !data) {
      console.warn(
        "oil card image download",
        String(error?.message ?? "empty"),
      );
      return null;
    }
    const bytes = new Uint8Array(await data.arrayBuffer());
    if (bytes.length === 0 || bytes.length > MAX_IMAGE_BYTES) return null;
    return { path, bytes, mimeType: oilCardImageMime(path) };
  } catch (e) {
    console.warn("oil card image choice", String(e).slice(0, 160));
    return null;
  }
}

/** الصورة تُرفع لواتساب مع الرسالة، فلا حاجة لنسختنا بعدها. */
export async function removeOilCardImage(
  supabase: SupabaseClient,
  path: string,
): Promise<void> {
  try {
    await writeClient(supabase).storage.from(OIL_CARD_IMAGE_BUCKET).remove([
      path,
    ]);
  } catch (e) {
    console.warn("oil card image remove", String(e).slice(0, 160));
  }
}
