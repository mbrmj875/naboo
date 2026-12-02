#!/usr/bin/env python3
"""مواصفات الزيوت والسوائل من دليل المالك الرسمي فقط.

الخطوات لكل مهمة في ملف jobs.json:
  1. ينزّل الصفحة أو ملف PDF من الرابط الرسمي (يُحفظ في --cache).
  2. يقصّ قسم «Recommended lubricants and capacities» / «Specifications».
  3. يعطي النص لـ Gemini (مجاني، بلا بحث) فيستخرج الأرقام مع نص منقول حرفياً.
  4. يتحقق آلياً أن كل رقم ولزوجة ونص منقول موجود فعلاً في نص الدليل.
     ما لم يمرّ بالتحقق لا يُعتمد.

  python official_specs.py jobs.json out.json [--cache DIR]

مهمة: {"make":"hyundai","model":"elantra","year_from":2021,"year_to":2025,
        "engines":["2.0","1.6"],"url":"https://ownersmanual.hyundai.com/...",
        "doc":"Hyundai CN7 2025 Owner's Manual (en_GN)","official":true}
"""
import hashlib, io, json, os, re, sys, time, urllib.request, urllib.error

sys.path.insert(0, os.path.dirname(__file__))
from gemini_research import gen  # noqa: E402

MODELS = ['gemini-3-flash-preview', 'gemini-3.8-flash', 'gemini-3.1-flash-lite', 'gemini-flash-lite-latest']
KEYS = re.compile(r'(recommended lubricants|lubricants and capacities|capacities|fluid capacit|engine oil.{0,40}(with|including) (oil )?filter|maintenance data|specifications)', re.I)

PROMPT = """Below is text from an OFFICIAL owner's manual: {doc}
CAR: {make} {model} {year_from}-{year_to}. Engines wanted: {engines}.
Market: Iraq. Iraq is in the "Middle East" / "GCC" / "General" market. When the text gives a separate value for
"Middle East" (or "except Europe/North America"), use that value.

Extract, for EACH wanted engine, ONLY what this text states. Never use outside knowledge; unknown -> null.
Engine oil capacity = drain and refill WITH filter (litres). Iraq is hot and dusty, so the SEVERE-use oil change
interval matters: take it from the maintenance schedule ("severe", "special operating conditions", "dusty"). ATF capacity = drain and refill if given, else null
(do not use total/dry fill; put total in "atf_total_l").
Return ONE JSON object only:
{{"engines": [{{"engine": "2.0", "engine_name": "as written",
   "capacity_l": number|null, "viscosity_primary": "5W-30"|null, "viscosity_alt": "...|null", "oil_spec": "...|null",
   "market_used": "Middle East|General|all|other",
   "atf": {{"type": "...", "capacity_l": number|null, "atf_total_l": number|null}}|null,
   "cvt": {{"type": "...", "capacity_l": number|null}}|null,
   "manual_gear": {{"type": "...", "capacity_l": number|null}}|null,
   "brake": {{"type": "DOT 3|DOT 4|..."}}|null,
   "coolant": {{"type": "...", "capacity_l": number|null}}|null,
   "power_steering": {{"type": "..."}}|null,
   "differential": {{"type": "...", "capacity_l": number|null}}|null,
   "interval_km": engine oil change interval in km under NORMAL use | null,
   "interval_km_severe": engine oil change interval in km under SEVERE use (hot climate, dusty roads, towing, short trips) | null,
   "quotes": {{"oil": "exact words copied from the text showing capacity", "viscosity": "exact words showing the viscosity",
     "interval_severe": "exact words showing the severe-use oil change interval, or null"}}}}],
 "notes": "anything important (e.g. value differs by market)"}}

TEXT:
{text}"""


def fetch(url: str, cache: str) -> bytes:
    os.makedirs(cache, exist_ok=True)
    p = os.path.join(cache, hashlib.sha1(url.encode()).hexdigest()[:16])
    if os.path.exists(p):
        return open(p, 'rb').read()
    req = urllib.request.Request(url, headers={'User-Agent': 'Mozilla/5.0'})
    with urllib.request.urlopen(req, timeout=120) as r:
        data = r.read()
    open(p, 'wb').write(data)
    return data


def html_text(b: bytes) -> str:
    import html
    t = b.decode('utf-8', 'ignore')
    t = re.sub(r'<script.*?</script>|<style.*?</style>', ' ', t, flags=re.S)
    t = re.sub(r'<(br|/p|/tr|/li|/h\d|/div)[^>]*>', '\n', t, flags=re.I)
    t = re.sub(r'</t[dh]>', ' | ', t, flags=re.I)
    t = html.unescape(re.sub(r'<[^>]+>', ' ', t))
    return re.sub(r'[ \t]+', ' ', re.sub(r'\n\s*\n+', '\n', t)).strip()


def pdf_section(b: bytes, max_pages: int = 24) -> str:
    from pypdf import PdfReader
    pages = [(i, (pg.extract_text() or '')) for i, pg in enumerate(PdfReader(io.BytesIO(b)).pages)]
    score = []
    for i, t in pages:
        if t.count('....') > 5:  # فهرس المحتويات
            continue
        visc = len(re.findall(r'\b\d{1,2}\s*W\s*-?\s*\d{2}\b', t))
        vol = len(re.findall(r'\d[.,]\d\s*(ℓ|l\b|L\b|lit|qt|liter|litre)', t, re.I))
        s = visc * 2 + vol + len(re.findall(r'\b(DOT\s*-?\s*[34]|ATF|coolant)\b', t, re.I)) + 6 * bool(re.search(r'lubricants and capacities|capacities', t, re.I))
        # جنرال موتورز: اللزوجة في صفحة «Engine Oil» (dexos / Viscosity Grade) بعيداً عن جدول السعات.
        s += 8 * bool(re.search(r'dexos|viscosity grade|recommended sae viscosity', t, re.I) and visc)
        if (visc or vol >= 2) and s >= 6:
            score.append((s, i))
    keep = set()
    for s, i in sorted(score, reverse=True)[:8]:
        keep.update({i - 1, i, i + 1})
    # جدول الصيانة: فترة تبديل الزيت في الاستعمال القاسي (العراق: حر وغبار).
    sched = [(len(re.findall(r'severe|dusty|special operating|harsh|extreme', t, re.I)), i) for i, t in pages
             if re.search(r'engine oil', t, re.I) and re.search(r'\d[\d,.]*\s*(km|kilomet)', t, re.I) and t.count('....') <= 5]
    for s, i in sorted((x for x in sched if x[0] >= 2), reverse=True)[:3]:
        keep.add(i)
    keep = sorted(k for k in keep if 0 <= k < len(pages))[:max_pages]
    return '\n'.join(f'--- page {k + 1} ---\n{pages[k][1]}' for k in keep)


def squash(s: str) -> str:
    return re.sub(r'[^a-z0-9.]', '', (s or '').lower().replace(',', '.'))


def num_in(n, text: str) -> bool:
    if n is None:
        return True
    v = float(n)
    forms = {f'{v:g}', f'{v:.1f}', f'{v:.2f}', f'{v:.1f}'.replace('.', ',')}
    return any(re.search(r'(?<![\d.,])' + re.escape(f) + r'(?![\d])', text) for f in forms)


def visc_in(v, text: str) -> bool:
    if not v:
        return True
    m = re.search(r'(\d{1,2})\s*W\s*-?\s*(\d{2})', v, re.I)
    if not m:
        return False
    return re.search(rf'(?<!\d){m[1]}\s*W\s*-?\s*{m[2]}', text, re.I) is not None


def check(e: dict, text: str) -> list[str]:
    bad = []
    if not num_in(e.get('capacity_l'), text):
        bad.append(f"capacity {e.get('capacity_l')} not in text")
    if not visc_in(e.get('viscosity_primary'), text):
        bad.append(f"viscosity {e.get('viscosity_primary')} not in text")
    flat = squash(text)
    for k, q in (e.get('quotes') or {}).items():
        if k == 'interval_severe':
            continue  # الفترة تُفحص برقمها في drop_unproven_intervals
        if q and squash(q)[:60] not in flat:
            bad.append(f'quote[{k}] not found verbatim')
    return bad


def km_in(n, text: str) -> bool:
    """«10,000 km» / «10 000» / «10000»."""
    v = int(n)
    forms = {str(v), f'{v:,}', f'{v:,}'.replace(',', ' '), f'{v:,}'.replace(',', '.')}
    return any(re.search(r'(?<![\d,.])' + re.escape(f) + r'(?![\d])', text) for f in forms)


def drop_unproven_intervals(e: dict, text: str) -> list[str]:
    dropped = []
    for k in ('interval_km', 'interval_km_severe'):
        v = e.get(k)
        if v is None:
            continue
        try:
            ok = 1000 <= int(v) <= 50000 and km_in(v, text)
        except (TypeError, ValueError):
            ok = False
        if not ok:
            dropped.append(f'{k}={v}'); e[k] = None
    return dropped


def drop_unproven_fluids(e: dict, text: str) -> list[str]:
    """سائل رقمه غير موجود في نص الدليل يُحذف رقمه وحده (يبقى نوعه إن وُجد في النص)."""
    dropped = []
    flat = squash(text)
    for k in ('atf', 'cvt', 'manual_gear', 'coolant', 'differential', 'brake', 'power_steering'):
        x = e.get(k)
        if not x:
            continue
        if isinstance(x, str):
            x = e[k] = {'type': x}
        if not isinstance(x, dict):
            dropped.append(k); e[k] = None
            continue
        for f in ('capacity_l', 'atf_total_l'):
            if x.get(f) is not None and not num_in(x[f], text):
                dropped.append(f'{k}.{f}={x[f]}'); x[f] = None
        t = squash(x.get('type', ''))
        if t and t[:12] not in flat:
            dropped.append(f'{k}.type'); e[k] = None
    return dropped


def ask(job: dict, text: str) -> dict:
    body = {'contents': [{'role': 'user', 'parts': [{'text': PROMPT.format(text=text[:60000], engines=', '.join(job['engines']), **{k: job[k] for k in ('doc', 'make', 'model', 'year_from', 'year_to')})}]}],
            'generationConfig': {'temperature': 0, 'responseMimeType': 'application/json'}}
    lite = json.loads(json.dumps(body))
    body['generationConfig']['thinkingConfig'] = {'thinkingLevel': 'low'}
    last = None
    for m in MODELS:
        r = gen(m, body if m.startswith('gemini-3-') or m.startswith('gemini-3.8') else lite)
        if 'error' in r:
            last = r['error']; continue
        t = ''.join(p.get('text', '') for p in (r.get('candidates') or [{}])[0].get('content', {}).get('parts', []))
        try:
            out = json.loads(t[t.find('{'): t.rfind('}') + 1]); out['_model'] = m; return out
        except Exception as ex:
            last = f'bad json from {m}: {ex}'
    return {'error': last}


def run(job: dict, cache: str) -> dict:
    try:
        b = fetch(job['url'], cache)
    except Exception as ex:
        return {**job, 'status': 'fetch_failed', 'error': str(ex)[:200]}
    text = pdf_section(b) if b[:4] == b'%PDF' else html_text(b)
    if len(text) < 200:
        return {**job, 'status': 'no_text', 'chars': len(text)}
    res = ask(job, text)
    if 'error' in res:
        return {**job, 'status': 'llm_failed', 'error': res['error']}
    rows = []
    for e in res.get('engines', []):
        bad = check(e, text)
        dropped = drop_unproven_fluids(e, text) + drop_unproven_intervals(e, text)
        rows.append({**e, 'checks_failed': bad, 'dropped': dropped, 'ok': not bad and e.get('capacity_l') is not None and bool(e.get('viscosity_primary'))})
    return {**job, 'status': 'done', 'model_used': res.get('_model'), 'notes': res.get('notes'), 'engines_found': rows, 'chars': len(text)}


if __name__ == '__main__':
    jobs = json.load(open(sys.argv[1]))
    out_path = sys.argv[2]
    cache = sys.argv[sys.argv.index('--cache') + 1] if '--cache' in sys.argv else os.path.join(os.path.dirname(out_path), 'cache')
    done = json.load(open(out_path)) if os.path.exists(out_path) else []
    seen = {(d['url'], d['model']) for d in done if d.get('status') == 'done'}
    for j in jobs:
        if (j['url'], j['model']) in seen:
            continue
        r = run(j, cache)
        done = [d for d in done if (d['url'], d['model']) != (j['url'], j['model'])] + [r]
        json.dump(done, open(out_path, 'w'), ensure_ascii=False, indent=1)
        okc = sum(1 for e in r.get('engines_found', []) if e['ok'])
        print(time.strftime('%H:%M:%S'), f"{j['make']} {j['model']} {j['year_from']}-{j['year_to']}: {r['status']} ok={okc}/{len(r.get('engines_found', []))} {r.get('error', '')[:120]}", flush=True)
        time.sleep(4)
