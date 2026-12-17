"use client";

import { useCallback, useEffect, useState } from "react";
import { AdminToastBanner } from "@/components/admin-toast";
import {
  computeEidUntil,
  formatBaghdad,
  formatEidEnd,
  GREETING_BODY_MAX,
  GREETING_TITLE_MAX,
  SEASONAL_KEYS,
  SEASONAL_LABELS,
  type SeasonalActive,
  type SeasonalConfig,
  type SeasonalKey,
} from "@/lib/seasonal-icon";
import { useAdminAction } from "@/lib/use-admin-action";

type State = { seasonal: SeasonalConfig; active: SeasonalActive };

const CHANGE_WARNING = "ستتغير أيقونة نابو عند كل المحلات الآن.";

/** بطاقة «أيقونة المناسبات» في صفحة الإعدادات. خطة: docs/specs/seasonal_app_icon_plan_ar.md */
export function SeasonalIconCard() {
  const [state, setState] = useState<State | null>(null);
  const [loadErr, setLoadErr] = useState<string | null>(null);
  const [greetings, setGreetings] = useState<SeasonalConfig["greetings"] | null>(null);

  const load = useCallback(async () => {
    setLoadErr(null);
    try {
      const res = await fetch("/api/seasonal-icon", { cache: "no-store" });
      const json = (await res.json()) as State & { error?: string };
      if (!res.ok) throw new Error(json.error ?? "تعذّر التحميل");
      setState({ seasonal: json.seasonal, active: json.active });
      setGreetings(json.seasonal.greetings);
    } catch (e) {
      setLoadErr(e instanceof Error ? e.message : "تعذّر التحميل");
    }
  }, []);

  useEffect(() => {
    void load();
  }, [load]);

  const { busy, toast, clearToast, run } = useAdminAction({ reload: load });

  const act = (body: object, confirmText: string | null, successMsg: string) => {
    if (confirmText && !window.confirm(confirmText)) return;
    void run({ url: "/api/seasonal-icon", body, successMsg });
  };

  if (loadErr) {
    return (
      <div className="alert" role="alert">
        <div>أيقونة المناسبات: {loadErr}</div>
        <button type="button" className="btn-ghost" onClick={() => void load()}>
          إعادة المحاولة
        </button>
      </div>
    );
  }
  if (!state || !greetings) {
    return <div className="dash-state">جاري تحميل أيقونة المناسبات…</div>;
  }

  const { seasonal, active } = state;
  const eidActive = active === "eid_fitr";
  const greetingsDirty = SEASONAL_KEYS.some(
    (k) =>
      greetings[k].title !== seasonal.greetings[k].title ||
      greetings[k].body !== seasonal.greetings[k].body,
  );

  return (
    <section className="acct-fieldset seasonal-card" aria-labelledby="seasonal-title">
      <h2 id="seasonal-title" className="seasonal-title">أيقونة المناسبات</h2>
      <AdminToastBanner toast={toast} onDismiss={clearToast} />

      <div className="seasonal-now">
        {/* eslint-disable-next-line @next/next/no-img-element */}
        <img src={`/seasonal/${active}.png`} alt="" width={72} height={72} />
        <div>
          <div className="muted">الآن عند المحلات</div>
          <strong>{SEASONAL_LABELS[active]}</strong>
          {seasonal.kill ? (
            <div className="seasonal-warn">الأيقونة الأصلية مفروضة على الجميع</div>
          ) : null}
        </div>
      </div>

      <div className="seasonal-row">
        <div>
          <strong>رمضان</strong>
          <div className="muted">
            {seasonal.ramadan.on
              ? `مفعّلة منذ ${formatBaghdad(seasonal.ramadan.changed_at)}`
              : "مطفأة"}
          </div>
        </div>
        {seasonal.ramadan.on ? (
          <button
            type="button"
            className="btn-primary"
            disabled={busy}
            onClick={() =>
              act(
                { action: "ramadan_off" },
                `إطفاء رمضان يبدأ أيقونة عيد الفطر الآن لمدة 4 أيام.\n${formatEidEnd(
                  computeEidUntil(new Date()),
                )}، بتوقيت بغداد.\n\n${CHANGE_WARNING}`,
                "أُطفئ رمضان وبدأ عيد الفطر",
              )
            }
          >
            إطفاء رمضان
          </button>
        ) : (
          <button
            type="button"
            className="btn-primary"
            disabled={busy}
            onClick={() =>
              act(
                { action: "ramadan_on" },
                `تشغيل أيقونة رمضان.${eidActive ? " سيُلغى العيد الحالي." : ""}\n\n${CHANGE_WARNING}`,
                "شُغّلت أيقونة رمضان",
              )
            }
          >
            تشغيل رمضان
          </button>
        )}
      </div>

      <div className="seasonal-row">
        <div>
          <strong>عيد الفطر</strong>
          <div className="muted">
            {eidActive
              ? `يعمل الآن · ${formatEidEnd(seasonal.eid_fitr.until)}`
              : "يبدأ تلقائياً عند إطفاء رمضان ويستمر 4 أيام"}
          </div>
        </div>
        {eidActive ? (
          <button
            type="button"
            className="btn-ghost"
            disabled={busy}
            onClick={() =>
              act({ action: "end_eid" }, `إنهاء العيد الآن.\n\n${CHANGE_WARNING}`, "انتهى العيد")
            }
          >
            إنهاء العيد الآن
          </button>
        ) : null}
      </div>

      <label className="rc-row">
        <input
          type="checkbox"
          checked={seasonal.new_year.enabled}
          disabled={busy}
          onChange={(e) =>
            act(
              { action: "new_year", enabled: e.target.checked },
              null,
              e.target.checked ? "فُعّلت أيقونة رأس السنة" : "أُطفئت أيقونة رأس السنة",
            )
          }
        />
        رأس السنة كل سنة تلقائياً (25/12 إلى 5/1)
      </label>

      <details className="seasonal-greetings">
        <summary>نصوص التهنئة</summary>
        <p className="muted">
          تظهر في نافذة صغيرة مرة واحدة لكل جهاز عند بداية كل مناسبة، على الشاشة الرئيسية فقط.
        </p>
        {SEASONAL_KEYS.map((k: SeasonalKey) => (
          <fieldset key={k} className="seasonal-greeting" disabled={busy}>
            <legend>{SEASONAL_LABELS[k]}</legend>
            <label className="acct-label">
              العنوان
              <input
                type="text"
                maxLength={GREETING_TITLE_MAX}
                value={greetings[k].title}
                onChange={(e) =>
                  setGreetings({ ...greetings, [k]: { ...greetings[k], title: e.target.value } })
                }
              />
            </label>
            <label className="acct-label">
              النص
              <textarea
                rows={2}
                maxLength={GREETING_BODY_MAX}
                value={greetings[k].body}
                onChange={(e) =>
                  setGreetings({ ...greetings, [k]: { ...greetings[k], body: e.target.value } })
                }
              />
            </label>
          </fieldset>
        ))}
        <div className="acct-form-row">
          <button
            type="button"
            className="btn-ghost"
            disabled={busy || !greetingsDirty}
            onClick={() => setGreetings(seasonal.greetings)}
          >
            تراجع
          </button>
          <button
            type="button"
            className="btn-primary"
            disabled={busy || !greetingsDirty}
            onClick={() => act({ action: "greetings", greetings }, null, "حُفظت نصوص التهنئة")}
          >
            حفظ النصوص
          </button>
        </div>
      </details>

      <div className="seasonal-row seasonal-kill">
        <div className="muted">لأي طارئ: يرجع الأيقونة الأصلية عند الجميع مهما كانت المناسبة.</div>
        {seasonal.kill ? (
          <button
            type="button"
            className="btn-ghost"
            disabled={busy}
            onClick={() =>
              act(
                { action: "kill", enabled: false },
                `إلغاء الفرض، فترجع أيقونة المناسبة الحالية.\n\n${CHANGE_WARNING}`,
                "أُلغي فرض الأيقونة الأصلية",
              )
            }
          >
            إلغاء الفرض
          </button>
        ) : (
          <button
            type="button"
            className="btn-ghost btn-danger"
            disabled={busy}
            onClick={() =>
              act(
                { action: "kill", enabled: true },
                `إرجاع الأيقونة الأصلية للجميع.\n\n${CHANGE_WARNING}`,
                "رجعت الأيقونة الأصلية للجميع",
              )
            }
          >
            إرجاع الأيقونة الأصلية للجميع
          </button>
        )}
      </div>
    </section>
  );
}
