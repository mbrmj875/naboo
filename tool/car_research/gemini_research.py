#!/usr/bin/env python3
"""يستخرج مواصفات الزيوت والسوائل من صفحة دليل المالك الرسمية عبر Gemini (url_context، مجاني).

الاستعمال:
  gemini_research.py "hyundai elantra 2013 1.6" URL [URL...] [--model gemini-3-flash-preview]
المفتاح من ~/.gemini-key ولا يُطبع. النتيجة JSON: الحقائق + نص منقول حرفياً + هل قُرئ الرابط.
البحث المجاني بـ Google غير متاح لهذا المفتاح (حصة 0)، فالروابط الرسمية تُعطى له.
"""
import json, os, sys, time, urllib.request, urllib.error

PROMPT = """Read ONLY these official manufacturer pages (owner's manual "Recommended lubricants and capacities" /
"Specifications" / maintenance data):
{urls}

CAR: {car}
Market: Iraq = Middle East / GCC / "General" market. When the page gives a separate value for
"Middle East" (or "except North America"), use that one.

Rules: copy values exactly as written on the page. If the page does not state a value for this exact
engine, write null. Never use your own knowledge. Engine oil capacity = drain and refill WITH filter.
Return ONE JSON object only:
{{"read_ok": true|false, "page_model": "model/year the page is for", "engine": "engine on the page",
 "capacity_l": number|null, "viscosity_primary": "...|null", "viscosity_alt": "...|null", "oil_spec": "...|null",
 "interval_km": number|null,
 "fluids": {{"atf": {{"type": "...", "capacity_l": number|null}}|null, "manual_gear": {{"type": "...", "capacity_l": number|null}}|null,
   "brake": {{"type": "..."}}|null, "coolant": {{"type": "...", "capacity_l": number|null}}|null,
   "power_steering": {{"type": "..."}}|null, "differential": {{"type": "...", "capacity_l": number|null}}|null}},
 "quotes": {{"capacity": "exact text from the page", "viscosity": "exact text", "atf": "exact text"}},
 "source_url": "the page URL used"}}"""

KEY = None


def gen(model: str, body: dict) -> dict:
    global KEY
    KEY = KEY or open(os.path.expanduser('~/.gemini-key')).read().strip()
    url = f'https://generativelanguage.googleapis.com/v1beta/models/{model}:generateContent?key={KEY}'
    for attempt in range(5):
        req = urllib.request.Request(url, json.dumps(body).encode(), {'Content-Type': 'application/json'})
        try:
            with urllib.request.urlopen(req, timeout=90) as r:
                return json.load(r)
        except urllib.error.HTTPError as e:
            msg = e.read().decode()[:300]
            # 503 = ضغط على النموذج: ننتقل لنموذج آخر بسرعة بدل الانتظار الطويل.
            if e.code == 503 and attempt < 1:
                time.sleep(5); continue
            if e.code in (429, 500) and attempt < 3:
                time.sleep(15 * (attempt + 1)); continue
            return {'error': f'HTTP {e.code}: {msg}'}
        except (TimeoutError, urllib.error.URLError, ConnectionError) as e:
            # مهلة = النموذج يفكر طويلاً؛ لا نعيد، ننتقل للنموذج التالي.
            return {'error': f'network: {e}'}
    return {'error': 'gave up'}


def research(car: str, urls: list[str], model: str = 'gemini-3-flash-preview') -> dict:
    body = {
        'contents': [{'role': 'user', 'parts': [{'text': PROMPT.format(car=car, urls='\n'.join(urls))}]}],
        'tools': [{'url_context': {}}],
        'generationConfig': {'temperature': 0},
    }
    resp = gen(model, body)
    if 'error' in resp:
        return {'car': car, 'error': resp['error']}
    cand = (resp.get('candidates') or [{}])[0]
    text = ''.join(p.get('text', '') for p in cand.get('content', {}).get('parts', []))
    fetched = [(u.get('retrievedUrl'), u.get('urlRetrievalStatus')) for u in cand.get('urlContextMetadata', {}).get('urlMetadata', [])]
    facts = None
    s, e = text.find('{'), text.rfind('}')
    if s >= 0 and e > s:
        try: facts = json.loads(text[s:e + 1])
        except Exception: pass
    return {'car': car, 'facts': facts, 'fetched': fetched, 'model': model, 'raw': None if facts else text[:800]}


if __name__ == '__main__':
    args = [a for a in sys.argv[1:]]
    model = 'gemini-3-flash-preview'
    if '--model' in args:
        i = args.index('--model'); model = args[i + 1]; del args[i:i + 2]
    print(json.dumps(research(args[0], args[1:], model), ensure_ascii=False, indent=1))
