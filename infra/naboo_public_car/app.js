/**
 * سجل السيارة للزبون على naboo.fun/c/{token}.
 * تقرأ نسخة السيارة بالرمز فقط عبر الدالة العامة car_public_get.
 * كل النصوص تُكتب بـ textContent: لا HTML من البيانات.
 */
(function () {
  const SUPABASE_URL = "https://rkofqwcuvbzrnmelvxhz.supabase.co";
  const ANON_KEY =
    "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6InJrb2Zxd2N1dmJ6cm5tZWx2eGh6Iiwicm9sZSI6ImFub24iLCJpYXQiOjE3NzYzNDEyNjksImV4cCI6MjA5MTkxNzI2OX0.F5x59dpqtEqQn_MrxA7S07qw6HH136ZMW_P7nfgGFkQ";
  const TOKEN = /^[A-Za-z0-9]{22,64}$/;
  const DAY = 86400000;
  const app = document.getElementById("app");

  function el(tag, cls, text) {
    const e = document.createElement(tag);
    if (cls) e.className = cls;
    if (text != null) e.textContent = String(text);
    return e;
  }

  function safeColor(c, fallback) {
    return typeof c === "string" && /^#[0-9a-fA-F]{6}$/.test(c) ? c : fallback;
  }

  function num(n) {
    return Number(n).toLocaleString("en-US");
  }

  function day(iso) {
    const d = parseDay(iso);
    if (!d) return "";
    return String(d.getDate()).padStart(2, "0") + "/" + String(d.getMonth() + 1).padStart(2, "0") + "/" + d.getFullYear();
  }

  function parseDay(iso) {
    if (typeof iso !== "string" || !/^\d{4}-\d{2}-\d{2}$/.test(iso)) return null;
    const [y, m, d] = iso.split("-").map(Number);
    return new Date(y, m - 1, d);
  }

  function message(title, body) {
    app.replaceChildren();
    const card = el("section", "car-card car-message");
    card.append(el("h1", null, title), el("p", null, body));
    app.append(card);
  }

  /**
   * تقدير موعد الغيار القادم من معدل السير بين الزيارات (كم/يوم).
   * يحتاج زيارتين بعداد وتاريخ؛ وإلا يبقى العداد وحده.
   */
  function estimate(r) {
    const next = r.next;
    if (!next || !(next.km > 0)) return null;
    const pts = (Array.isArray(r.visits) ? r.visits : [])
      .filter((v) => v.kind === "oil" && v.km > 0 && parseDay(v.date))
      .map((v) => ({ km: v.km, t: parseDay(v.date).getTime() }));
    if (!pts.length) return null;
    const last = pts[0];
    const first = pts[pts.length - 1];
    const days = (last.t - first.t) / DAY;
    const out = { lastKm: last.km, lastT: last.t };
    if (pts.length >= 2 && days >= 7 && last.km > first.km) {
      const rate = (last.km - first.km) / days;
      const dueT = last.t + ((next.km - last.km) / rate) * DAY;
      out.dueT = dueT;
      out.total = Math.max(1, (dueT - last.t) / DAY);
    }
    return out;
  }

  const WA_ICON =
    "M12 2a10 10 0 0 0-8.6 15.1L2 22l5-1.3A10 10 0 1 0 12 2Zm0 18.2a8.2 8.2 0 0 1-4.2-1.2l-.3-.2-3 .8.8-2.9-.2-.3A8.2 8.2 0 1 1 12 20.2Zm4.5-6.1c-.2-.1-1.5-.7-1.7-.8s-.4-.1-.6.1-.7.8-.8 1-.3.2-.5.1a6.7 6.7 0 0 1-3.3-2.9c-.2-.4.2-.4.7-1.3a.4.4 0 0 0 0-.4l-.8-1.9c-.2-.5-.4-.4-.6-.4h-.5a1 1 0 0 0-.7.3 3 3 0 0 0-.9 2.2 5.2 5.2 0 0 0 1.1 2.7 11.8 11.8 0 0 0 4.5 4c1.7.7 2.3.8 3.2.6a2.7 2.7 0 0 0 1.7-1.2 2.2 2.2 0 0 0 .2-1.2c-.1-.1-.3-.2-.5-.3Z";

  function whatsappLink(r) {
    const n = r.store && r.store.whatsapp;
    if (!n || !/^964\d{10}$/.test(n)) return null;
    const car = [r.car && r.car.name, r.car && r.car.model].filter(Boolean).join(" ");
    const text = "مرحباً، أريد حجز موعد غيار" + (car ? " لسيارتي " + car : "");
    return "https://wa.me/" + n + "?text=" + encodeURIComponent(text);
  }

  function nextCard(r) {
    const next = r.next;
    if (!next || !(next.km > 0)) return null;
    const unit = next.unit || "كم";
    const box = el("section", "car-next");
    box.append(el("span", "car-next-label", "الغيار القادم"));
    box.append(el("strong", "car-next-km", "عند " + num(next.km) + " " + unit));
    const est = estimate(r);
    if (est && est.dueT) {
      const now = Date.now();
      const left = Math.round((est.dueT - now) / DAY);
      const bar = el("div", "car-bar");
      const fill = el("span");
      const done = Math.min(1, Math.max(0, (now - est.lastT) / DAY / est.total));
      fill.style.width = Math.round(done * 100) + "%";
      if (left < 0) bar.classList.add("late");
      bar.append(fill);
      box.append(bar);
      let txt;
      if (left > 1) txt = "بعد نحو " + num(left) + " يوماً (تقريباً " + day(isoOf(est.dueT)) + ")";
      else if (left >= 0) txt = "موعده الآن تقريباً";
      else txt = "تجاوز موعده بنحو " + num(-left) + " يوماً";
      box.append(el("p", "car-next-when", txt));
      box.append(el("small", null, "تقدير من سير سيارتك بين الزيارات، والعداد هو الأصح."));
    }
    return box;
  }

  function isoOf(t) {
    const d = new Date(t);
    return d.getFullYear() + "-" + String(d.getMonth() + 1).padStart(2, "0") + "-" + String(d.getDate()).padStart(2, "0");
  }

  function visitItem(v) {
    const li = el("li");
    const top = el("div", "car-visit-top");
    top.append(el("strong", null, v.kind === "wash" ? "غسيل" : "غيار زيت"));
    top.append(el("span", null, [day(v.date), v.km > 0 ? num(v.km) + " " + (v.unit || "كم") : ""].filter(Boolean).join(" · ")));
    li.append(top);
    const rows = [
      ["الزيت", v.oil],
      ["هيدروليك القير", v.gear],
      ["هيدروليك الباور", v.power],
      ["الفلاتر", Array.isArray(v.filters) ? v.filters.join("، ") : null],
    ];
    for (const [k, val] of rows) {
      if (!val) continue;
      const p = el("p");
      p.append(el("b", null, k + ": "), document.createTextNode(String(val)));
      li.append(p);
    }
    return li;
  }

  function render(r) {
    app.replaceChildren();
    app.style.setProperty("--accent", safeColor(r.colors && r.colors.accent, "#1f2937"));
    app.style.setProperty("--on-accent", safeColor(r.colors && r.colors.onAccent, "#ffffff"));
    const store = r.store || {};
    const car = r.car || {};
    const card = el("section", "car-card");

    const head = el("header", "car-head");
    head.append(el("h1", null, store.name || "المحل"));
    if (store.address) head.append(el("p", null, store.address));
    if (store.phone) {
      const a = el("a", "car-phone", store.phone);
      a.href = "tel:" + String(store.phone).replace(/[^0-9+]/g, "");
      head.append(a);
    }
    card.append(head);

    const title = el("div", "car-title");
    const name = [car.name, car.model].filter(Boolean).join(" ");
    title.append(el("strong", null, name || "سيارتك"));
    if (car.engine) title.append(el("span", "car-sub", "محرك " + car.engine));
    if (r.plate) {
      // اللوحة من اليسار إلى اليمين كما في التطبيق، وإلا انقلبت أرقامها.
      const p = el("span", "car-plate", r.plate);
      p.dir = "ltr";
      title.append(p);
    }
    card.append(title);

    const nx = nextCard(r);
    if (nx) card.append(nx);

    const visits = Array.isArray(r.visits) ? r.visits : [];
    const h = el("h2", "car-h", visits.length ? "سجل الزيارات (" + num(visits.length) + ")" : "لا زيارات بعد");
    card.append(h);
    if (visits.length) {
      const ul = el("ul", "car-visits");
      for (const v of visits) ul.append(visitItem(v));
      card.append(ul);
    }
    card.append(el("p", "car-thanks", "شكراً لثقتكم"));
    app.append(card);

    const wa = whatsappLink(r);
    if (wa) {
      const a = el("a", "car-wa");
      a.href = wa;
      a.target = "_blank";
      a.rel = "noopener noreferrer";
      const svg = document.createElementNS("http://www.w3.org/2000/svg", "svg");
      svg.setAttribute("viewBox", "0 0 24 24");
      svg.setAttribute("aria-hidden", "true");
      const path = document.createElementNS("http://www.w3.org/2000/svg", "path");
      path.setAttribute("fill", "currentColor");
      path.setAttribute("d", WA_ICON);
      svg.append(path);
      a.append(svg, document.createTextNode("احجز غيارك على واتساب"));
      app.append(a);
    }
    document.title = (name || "سجل سيارتك") + (store.name ? " — " + store.name : "");
  }

  function demo() {
    const t = (d) => isoOf(Date.now() - d * DAY);
    return {
      v: 1,
      car: { name: "تويوتا كامري", model: "2018", engine: "2.5" },
      plate: "بصرة 12•••6 أ",
      next: { km: 100000, unit: "كم" },
      visits: [
        { kind: "oil", date: t(40), km: 95000, unit: "كم", oil: "Total Quartz 5W-30 4 لتر", filters: ["فلتر زيت", "فلتر هواء"] },
        { kind: "wash", date: t(70) },
        { kind: "oil", date: t(130), km: 90000, unit: "كم", oil: "Total Quartz 5W-30 4 لتر", gear: "Dexron III" },
      ],
      store: { name: "مركز تجريبي", address: "البصرة", phone: "0780 000 0000", whatsapp: "9647800000000" },
      colors: { accent: "#0f766e", onAccent: "#ffffff" },
    };
  }

  async function main() {
    if (new URLSearchParams(location.search).get("demo") === "1") {
      render(demo());
      return;
    }
    const parts = location.pathname.split("/").filter(Boolean);
    const token = parts[0] === "c" ? parts[1] || "" : "";
    if (!TOKEN.test(token)) {
      message("السجل غير موجود", "تأكد من الملصق، أو اطلب من المحل ملصقاً جديداً.");
      return;
    }
    try {
      const res = await fetch(SUPABASE_URL + "/rest/v1/rpc/car_public_get", {
        method: "POST",
        headers: {
          apikey: ANON_KEY,
          Authorization: "Bearer " + ANON_KEY,
          "Content-Type": "application/json",
        },
        body: JSON.stringify({ p_token: token }),
        cache: "no-store",
      });
      if (!res.ok) throw new Error("HTTP " + res.status);
      const r = await res.json();
      if (!r || typeof r !== "object") {
        message("السجل غير جاهز بعد", "إن طُبع الملصق للتو فسيظهر السجل بعد دقائق. للاستفسار تواصل مع المحل.");
      } else if (r.state === "revoked") {
        message("هذا الملصق لم يعد فعّالاً", "اطلب ملصقاً جديداً من المحل.");
      } else {
        render(r);
      }
    } catch (e) {
      message("تعذّر تحميل السجل", "تأكد من الإنترنت ثم أعد مسح الملصق.");
    }
  }

  main();
})();
