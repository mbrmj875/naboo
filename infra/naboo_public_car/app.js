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

  // شعار المحل يأتي صورة مضمّنة فقط (لا روابط خارجية).
  function safeLogo(v) {
    return typeof v === "string" && v.length < 40000 &&
      /^data:image\/(png|jpeg|webp);base64,[A-Za-z0-9+/]+=*$/.test(v) ? v : null;
  }

  function byNaboo() {
    const a = el("a", "car-by");
    a.href = "https://naboo.fun/";
    a.target = "_blank";
    a.rel = "noopener";
    const img = el("img");
    img.src = "/assets/images/favicon-192.png";
    img.alt = "";
    img.width = 22;
    img.height = 22;
    a.append(img, el("span", null, "بواسطة نابو"));
    return a;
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

  // شعار تجريبي لصفحة ?demo=1 فقط.
  const DEMO_LOGO = "data:image/png;base64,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";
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
    const logo = safeLogo(store.logo);
    if (logo) {
      const plate = el("div", "car-logo");
      const img = el("img");
      img.src = logo;
      img.alt = "";
      img.decoding = "async";
      plate.append(img);
      head.append(plate);
    }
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
    app.append(byNaboo());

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
      store: { name: "مركز تجريبي", address: "البصرة", phone: "0780 000 0000", whatsapp: "9647800000000", logo: DEMO_LOGO },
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
