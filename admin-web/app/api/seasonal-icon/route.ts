import { NextResponse } from "next/server";
import { broadcastAppConfigChanged } from "@/lib/app-config-broadcast";
import {
  activeOccasion,
  applySeasonalAction,
  parseAction,
  parseSeasonal,
} from "@/lib/seasonal-icon";
import { getSupabaseAdmin } from "@/lib/supabase-admin";

// أيقونة المناسبات: قراءة الحالة وتنفيذ إجراء واحد في كل طلب.
// الحسابات (موعد نهاية العيد) على الخادم حتى تكون كل الأجهزة على نفس الموعد.

async function readConfig() {
  const supabase = getSupabaseAdmin();
  const { data, error } = await supabase
    .from("app_remote_config")
    .select("config")
    .eq("id", 1)
    .maybeSingle();
  if (error) throw new Error(error.message);
  const config =
    data?.config && typeof data.config === "object"
      ? (data.config as Record<string, unknown>)
      : {};
  return { supabase, config };
}

export async function GET() {
  try {
    const { config } = await readConfig();
    const seasonal = parseSeasonal(config.seasonal);
    const now = new Date();
    return NextResponse.json({
      seasonal,
      active: activeOccasion(seasonal, now),
      now: now.toISOString(),
    });
  } catch (e) {
    const msg = e instanceof Error ? e.message : "خطأ";
    return NextResponse.json({ error: msg }, { status: 500 });
  }
}

export async function POST(req: Request) {
  try {
    const action = parseAction(await req.json().catch(() => null));
    if (!action) {
      return NextResponse.json({ error: "إجراء غير معروف" }, { status: 400 });
    }
    const { supabase, config } = await readConfig();
    const now = new Date();
    const result = applySeasonalAction(parseSeasonal(config.seasonal), action, now);
    if (!result.ok) {
      return NextResponse.json({ error: result.error }, { status: 400 });
    }
    // دمج: كل مفاتيح الإعداد الأخرى (الصيانة، الإصدارات، المساعد…) تبقى كما هي.
    const { error } = await supabase.from("app_remote_config").upsert(
      {
        id: 1,
        config: { ...config, seasonal: result.config },
        updated_at: now.toISOString(),
      },
      { onConflict: "id" },
    );
    if (error) {
      return NextResponse.json({ error: error.message }, { status: 400 });
    }
    const broadcast = await broadcastAppConfigChanged();
    return NextResponse.json({
      ok: true,
      seasonal: result.config,
      active: activeOccasion(result.config, now),
      broadcast,
    });
  } catch (e) {
    const msg = e instanceof Error ? e.message : "خطأ";
    return NextResponse.json({ error: msg }, { status: 500 });
  }
}
