/**
 * تنبيه كل أجهزة نابو المتصلة أن تعيد قراءة app_remote_config الآن.
 *
 * رسالة بث بلا بيانات على القناة العامة `app-config` (الحدث `changed`) عبر
 * واجهة Realtime REST، بلا اشتراك من الخادم. التطبيق يستمع على نفس اتصال
 * المزامنة المفتوح أصلاً، ثم يقرأ الإعداد بنفسه (قراءة عامة).
 *
 * فشل البث لا يُفشل الحفظ: الأجهزة تقرأ الإعداد أيضاً عند الإقلاع والرجوع للتطبيق.
 */
export const APP_CONFIG_TOPIC = "app-config";
export const APP_CONFIG_EVENT = "changed";

export async function broadcastAppConfigChanged(): Promise<boolean> {
  const url = process.env.NEXT_PUBLIC_SUPABASE_URL;
  const key = process.env.SUPABASE_SERVICE_ROLE_KEY;
  if (!url || !key) return false;
  try {
    const res = await fetch(`${url}/realtime/v1/api/broadcast`, {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        apikey: key,
        Authorization: `Bearer ${key}`,
      },
      body: JSON.stringify({
        messages: [
          {
            topic: APP_CONFIG_TOPIC,
            event: APP_CONFIG_EVENT,
            payload: { at: new Date().toISOString() },
            private: false,
          },
        ],
      }),
      signal: AbortSignal.timeout(5000),
    });
    return res.ok;
  } catch {
    return false;
  }
}
