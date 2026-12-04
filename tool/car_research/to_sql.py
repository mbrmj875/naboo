#!/usr/bin/env python3
"""يحوّل نتائج official_specs.py المجتازة للتحقق إلى SQL لجدول assistant_car_specs.

  python to_sql.py results/hyundai_kia.json [more.json ...] > out.sql

- كل محرك مرّ بالتحقق: يحذف الصفوف المتداخلة لنفس السيارة والمحرك (عدا ما أقفله صاحب المشروع
  بيده) ويكتب صفاً رسمياً واحداً، ويجمع عدد مرات الاستعمال (hits).
- أرقام فلتر الزيت من الصفوف المحذوفة تُنقل للصف الرسمي (الدليل لا يذكرها).
- notes = official:ME (دليل الشرق الأوسط/العام) أو official:US (دليل أمريكي/كندي: الكميات فقط).
"""
import json, re, sys


def q(v):
    if v is None:
        return 'null'
    if isinstance(v, (int, float)):
        return repr(float(v)) if isinstance(v, float) else str(v)
    return "'" + str(v).replace("'", "''") + "'"


def norm(s: str) -> str:
    """مثل norm() في car_spec.ts: «x-trail» → «x trail»."""
    return re.sub(r'[^a-z0-9\u0621-\u064a]+', ' ', s.strip().lower()).strip()


def eng(e: str) -> str | None:
    m = re.search(r'(\d)[.,](\d)', e or '')
    return f'{m[1]}.{m[2]}' if m else None


def fluid(x, total_key=True):
    if not x or not x.get('type'):
        return None
    out = {'type': str(x['type'])[:80]}
    if x.get('capacity_l'):
        out['capacity_l'] = float(x['capacity_l'])
    elif total_key and x.get('atf_total_l'):
        out['type'] += f" (السعة الكلية {x['atf_total_l']} لتر)"
    return out


def fluids(e: dict) -> dict:
    f = {}
    atf = fluid(e.get('atf')) or fluid(e.get('cvt'))
    if atf: f['atf'] = atf
    for k in ('manual_gear', 'coolant', 'differential'):
        v = fluid(e.get(k), False)
        if v: f[k] = v
    for k in ('brake', 'power_steering'):
        if (e.get(k) or {}).get('type'):
            f[k] = {'type': str(e[k]['type'])[:80]}
    return f


def rows(path: str):
    for job in json.load(open(path)):
        if job.get('status') != 'done':
            continue
        market = job.get('market', 'ME') if job.get('market', 'ME') in ('ME', 'US', 'INTL') else 'US'
        for e in job.get('engines_found', []):
            if not e.get('ok') or not eng(e.get('engine', '')):
                continue
            yield job, e, market


def visc_fix(e: dict) -> None:
    """عمود viscosity_alt يقبل لزوجة واحدة: الأولى فيه والبقية في notes."""
    vs = [re.sub(r'W-?', 'W-', x) for x in re.findall(r'\d{1,2}W-?\d{2}', e.get('viscosity_alt') or '', re.I)]
    e['viscosity_alt'] = vs[0] if vs else None
    if len(vs) > 1:
        e['engine_name'] = f"{e.get('engine_name') or ''} | لزوجات مسموحة أيضاً في الدليل: {', '.join(vs[1:])}"
    if e.get('viscosity_primary'):
        e['viscosity_primary'] = re.sub(r'W-?', 'W-', e['viscosity_primary'])


def interval(e: dict) -> str:
    """العراق حر وغبار = استعمال قاسي: الفترة القاسية إن ذكرها الدليل، والعادية في notes."""
    sev, norm_ = e.get('interval_km_severe'), e.get('interval_km')
    if sev and norm_ and int(norm_) != int(sev):
        e['engine_name'] = f"{e.get('engine_name') or ''} | الفترة العادية {int(norm_)} كم، والقاسية (حر وغبار) {int(sev)} كم"
    v = sev or norm_
    return str(int(v)) if v and 1000 <= int(v) <= 50000 else 'null'


def sql(job, e, market) -> str:
    visc_fix(e)
    make, model, yf, yt, engine = norm(job['make']), norm(job['model']), job['year_from'], job['year_to'], eng(e['engine'])
    src = [{'url': job['url'], 'title': job['doc'], 'official': True, 'market': market,
            'quote': ((e.get('quotes') or {}).get('oil') or '')[:200]}]
    iv = interval(e)  # قبل notes: يضيف الفترة العادية/القاسية إلى engine_name
    notes = f"official:{market} {e.get('engine_name') or ''}".strip()[:400]
    where = (f"make={q(make)} and model={q(model)} and engine={q(engine)} and year_from<={yt} and year_to>={yf} "
             f"and (not coalesce(locked,false) or coalesce(notes,'') like 'official:%')")
    return (f"with old as (delete from public.assistant_car_specs where {where} returning hits, oil_filter_refs)\n"
            f"insert into public.assistant_car_specs (make, model, year_from, year_to, engine, fuel, oil_capacity_l, viscosity_primary, "
            f"viscosity_alt, oil_spec, oil_filter_refs, interval_km, notes, sources, confidence, locked, hits, fluids, updated_at)\n"
            f"select {q(make)}, {q(model)}, {yf}, {yt}, {q(engine)}, {q(job.get('fuel'))}, {float(e['capacity_l'])}, "
            f"{q(e.get('viscosity_primary'))}, {q(e.get('viscosity_alt'))}, {q(e.get('oil_spec'))}, (select coalesce(jsonb_agg(distinct x), '[]'::jsonb) from old, jsonb_array_elements(coalesce(old.oil_filter_refs, '[]'::jsonb)) x), {iv}, {q(notes)}, "
            f"{q(json.dumps(src, ensure_ascii=False))}::jsonb, 'verified', true, (select coalesce(sum(hits),0) from old), "
            f"{q(json.dumps(fluids(e), ensure_ascii=False))}::jsonb, now();")


TURBO = re.compile(r'turbo|t-?gdi|\bT\b', re.I)


def dedupe(items):
    """محركان بنفس الحجم (سوناتا 2.0 MPI و2.0 T-GDI): يبقى العادي، ويُذكر الآخر في notes."""
    groups = {}
    for job, e, market in items:
        groups.setdefault((job['make'], job['model'], job['year_from'], eng(e['engine'])), []).append((job, e, market))
    for g in groups.values():
        g.sort(key=lambda x: bool(TURBO.search(x[1].get('engine_name') or '')))
        job, e, market = g[0]
        for _, o, _ in g[1:]:
            e['engine_name'] = f"{e.get('engine_name') or ''}؛ أيضاً {o.get('engine_name')}: {o['capacity_l']} لتر {o.get('viscosity_primary')}"
        yield job, e, market


if __name__ == '__main__':
    out = [sql(*r) for r in dedupe([r for p in sys.argv[1:] for r in rows(p)])]
    print('\n'.join(out))
    print(f'-- {len(out)} rows', file=sys.stderr)
