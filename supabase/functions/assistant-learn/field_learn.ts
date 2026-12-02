/**
 * ق3 (docs/specs/assistant_field_learning_plan_ar.md): التعلّم الليلي من بطاقات المحلات.
 * 1. يفهم اسم السيارة كما كتبه المحل («نيسان سني»، «اوبامه») من جدول الأسماء الشعبية.
 * 2. اسم غير معروف: نموذج سريع بلا بحث يقترح الشركة والموديل، ويُحفظ «للمراجعة» فقط
 *    (لا يستعمله المساعد حتى يوافق صاحب المشروع).
 * الإحصاء نفسه يُحسب عند السؤال (assistant_field_stats)، فلا جدول إضافي.
 */
import type { SupabaseClient } from 'https://esm.sh/@supabase/supabase-js@2.49.1';
import { chat, type Usage, ZERO_USAGE } from '../_shared/llm.ts';
import { norm, normMake } from '../assistant-chat/car_spec.ts';

export type Alias = { make: string; model: string; status: string };

/** الاسم كاملاً، ثم بلا الكلمة الأولى (الشركة)، ثم بلا الأخيرة («النترا اصلي»). */
export function resolveName(raw: string, aliases: Map<string, Alias>): Alias | null {
  const t = norm(raw).split(' ').filter(Boolean);
  if (!t.length) return null;
  const tries = [t.join(' '), t.slice(1).join(' '), t.slice(0, -1).join(' '), t.slice(1, -1).join(' '), t[t.length - 1]];
  for (const k of tries) {
    const a = k ? aliases.get(k) : undefined;
    if (a) return a;
  }
  return null;
}

const NAME_PROMPT = `أسماء سيارات كما يكتبها عمّال محلات تبديل الزيت في العراق (لهجة، أخطاء إملائية، أسماء شعبية).
لكل اسم: الشركة والموديل بالإنجليزية بحروف صغيرة كما في الكتالوج العالمي (مثل {"make":"nissan","model":"sunny"}).
إن لم تكن متأكداً فاكتب null. لا تخمّن.
أجب بكائن JSON واحد فقط: {"items":[{"name":"الاسم كما هو","make":"...","model":"..."}]}`;

export function parseNameGuesses(text: string): { name: string; make: string; model: string }[] {
  const a = text.indexOf('{');
  const b = text.lastIndexOf('}');
  if (a < 0 || b <= a) return [];
  try {
    const o = JSON.parse(text.slice(a, b + 1)) as { items?: unknown[] };
    return (o.items ?? []).flatMap((x) => {
      const i = x as Record<string, unknown>;
      const make = typeof i.make === 'string' ? normMake(i.make) : '';
      const model = typeof i.model === 'string' ? norm(i.model) : '';
      const name = typeof i.name === 'string' ? i.name : '';
      return make && model && name && /^[a-z0-9 ]+$/.test(make + model) ? [{ name, make, model: model.slice(0, 60) }] : [];
    });
  } catch {
    return [];
  }
}

export async function learnField(admin: SupabaseClient): Promise<Record<string, unknown> & { usage: Usage }> {
  const { data: al } = await admin.from('assistant_car_aliases').select('alias_norm, make, model, status').limit(5000);
  const aliases = new Map<string, Alias>((al ?? []).map((r) => [String(r.alias_norm), { make: String(r.make), model: String(r.model), status: String(r.status ?? 'approved') }]));
  const approved = new Map([...aliases].filter(([, a]) => a.status !== 'review'));

  const { data: facts } = await admin.from('assistant_field_facts').select('id, car_raw').is('learned_at', null).limit(2000);
  const byMatch = new Map<string, number[]>();
  const unknown = new Map<string, string>();
  for (const f of facts ?? []) {
    const a = resolveName(String(f.car_raw), approved);
    if (a) {
      const k = `${a.make}|${a.model}`;
      byMatch.set(k, [...(byMatch.get(k) ?? []), Number(f.id)]);
    } else if (!resolveName(String(f.car_raw), aliases)) {
      unknown.set(norm(String(f.car_raw)), String(f.car_raw));
    }
  }
  const now = new Date().toISOString();
  for (const [k, ids] of byMatch) {
    const [make, model] = k.split('|');
    for (let i = 0; i < ids.length; i += 200) {
      await admin.from('assistant_field_facts').update({ make, model, learned_at: now }).in('id', ids.slice(i, i + 200));
    }
  }

  // الأسماء الجديدة: 40 اسماً في الليلة على الأكثر، تذهب للمراجعة.
  let usage = ZERO_USAGE;
  let proposed = 0;
  const names = [...unknown.values()].slice(0, 40);
  if (names.length) {
    const r = await chat({
      messages: [{ role: 'system', content: NAME_PROMPT }, { role: 'user', content: names.join('\n') }],
      maxTokens: 3000, temperature: 0, json: true,
    }, 60_000).catch(() => null);
    if (r) {
      usage = r.usage;
      const rows = parseNameGuesses(r.text)
        .map((g) => ({ alias_norm: norm(g.name).slice(0, 60), make: g.make, model: g.model, status: 'review' }))
        .filter((g) => g.alias_norm && !aliases.has(g.alias_norm));
      if (rows.length) {
        await admin.from('assistant_car_aliases').upsert(rows, { onConflict: 'alias_norm', ignoreDuplicates: true });
        proposed = rows.length;
      }
    }
  }
  const matched = [...byMatch.values()].reduce((n, ids) => n + ids.length, 0);
  return { stage: 'learn_field', facts: facts?.length ?? 0, matched, unknown_names: unknown.size, proposed_for_review: proposed, usage };
}
