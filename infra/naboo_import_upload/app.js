/**
 * صفحة رفع ملف الاستيراد naboo.fun/u#CODE.
 * ترفع الملف إلى الحاوية الخاصة import-uploads بالمفتاح العام؛ سياسة الحاوية لا
 * تقبل إلا رمزاً صالحاً لم يُرفع عليه شيء. ثم تؤكد بـ import_upload_done فيُغلق
 * الرمز. الرمز في جزء # من الرابط فلا يصل إلى سجلات الخادم.
 */
(function () {
  const SUPABASE_URL = "https://rkofqwcuvbzrnmelvxhz.supabase.co";
  const ANON_KEY =
    "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6InJrb2Zxd2N1dmJ6cm5tZWx2eGh6Iiwicm9sZSI6ImFub24iLCJpYXQiOjE3NzYzNDEyNjksImV4cCI6MjA5MTkxNzI2OX0.F5x59dpqtEqQn_MrxA7S07qw6HH136ZMW_P7nfgGFkQ";
  const CODE = /^[A-HJ-NP-Z2-9]{8}$/;
  const EXT = ["xlsx", "xlsm", "xls", "csv", "tsv", "txt", "db", "sqlite", "sqlite3"];
  const MAX = 25 * 1024 * 1024;

  const form = document.getElementById("form");
  const codeIn = document.getElementById("code");
  const fileIn = document.getElementById("file");
  const drop = document.getElementById("drop");
  const fileName = document.getElementById("fileName");
  const send = document.getElementById("send");
  const status = document.getElementById("status");
  let file = null;
  let busy = false;

  function normCode(v) {
    return String(v || "").toUpperCase().replace(/[^A-Z0-9]/g, "").slice(0, 8);
  }

  function say(text, kind) {
    status.textContent = text;
    status.className = "up-status" + (kind ? " " + kind : "");
  }

  function extOf(name) {
    const i = name.lastIndexOf(".");
    return i < 0 ? "" : name.slice(i + 1).toLowerCase();
  }

  function refresh() {
    send.disabled = busy || !file || !CODE.test(codeIn.value);
  }

  function setFile(f) {
    file = null;
    if (!f) { fileName.textContent = "اختر الملف أو اسحبه إلى هنا"; refresh(); return; }
    if (!EXT.includes(extOf(f.name))) {
      say("نوع الملف غير مدعوم. أرسل ملف Excel أو CSV أو نسخة البرنامج القديم.", "bad");
    } else if (f.size > MAX) {
      say("الملف أكبر من 25 ميغابايت.", "bad");
    } else if (f.size === 0) {
      say("الملف فارغ.", "bad");
    } else {
      file = f;
      say("");
    }
    fileName.textContent = f.name;
    refresh();
  }

  const fromHash = normCode(decodeURIComponent(location.hash.replace(/^#/, "")));
  if (fromHash) codeIn.value = fromHash;
  codeIn.addEventListener("input", function () {
    const v = normCode(codeIn.value);
    if (v !== codeIn.value) codeIn.value = v;
    refresh();
  });
  fileIn.addEventListener("change", function () { setFile(fileIn.files && fileIn.files[0]); });
  ["dragenter", "dragover"].forEach(function (t) {
    drop.addEventListener(t, function (e) { e.preventDefault(); drop.classList.add("over"); });
  });
  ["dragleave", "drop"].forEach(function (t) {
    drop.addEventListener(t, function (e) { e.preventDefault(); drop.classList.remove("over"); });
  });
  drop.addEventListener("drop", function (e) {
    const f = e.dataTransfer && e.dataTransfer.files && e.dataTransfer.files[0];
    if (f) setFile(f);
  });

  async function rpc(name, body) {
    const res = await fetch(SUPABASE_URL + "/rest/v1/rpc/" + name, {
      method: "POST",
      headers: { apikey: ANON_KEY, Authorization: "Bearer " + ANON_KEY, "Content-Type": "application/json" },
      body: JSON.stringify(body),
      cache: "no-store",
    });
    if (!res.ok) throw new Error("HTTP " + res.status);
    return res.json();
  }

  form.addEventListener("submit", async function (e) {
    e.preventDefault();
    const code = codeIn.value;
    if (busy || !file || !CODE.test(code)) return;
    busy = true;
    refresh();
    say("جاري الإرسال…");
    try {
      const path = code + "/file." + extOf(file.name);
      const up = await fetch(SUPABASE_URL + "/storage/v1/object/import-uploads/" + path, {
        method: "POST",
        headers: {
          apikey: ANON_KEY,
          Authorization: "Bearer " + ANON_KEY,
          "Content-Type": file.type || "application/octet-stream",
          "x-upsert": "false",
        },
        body: file,
      });
      if (!up.ok) {
        say(up.status === 413
          ? "الملف أكبر من المسموح."
          : "الرمز مستعمل أو منتهي. اطلب رمزاً جديداً من الهاتف.", "bad");
        return;
      }
      const r = await rpc("import_upload_done", { p_code: code, p_name: file.name });
      if (r && r.ok) {
        say("وصل الملف إلى هاتفك. أكمل من هناك.", "ok");
        codeIn.value = "";
        history.replaceState(null, "", location.pathname);
        return;
      }
      say(r && r.error === "expired"
        ? "انتهت صلاحية الرمز. اطلب رمزاً جديداً من الهاتف."
        : "الرمز مستعمل أو منتهي. اطلب رمزاً جديداً من الهاتف.", "bad");
    } catch (err) {
      say("تعذّر الإرسال. تأكد من الاتصال وحاول مجدداً.", "bad");
    } finally {
      busy = false;
      refresh();
    }
  });

  refresh();
})();
