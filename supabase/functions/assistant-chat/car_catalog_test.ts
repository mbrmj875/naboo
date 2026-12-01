import { assert, assertEquals } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import { aliasRows, CATALOG, seedList } from './car_catalog.ts';
import { norm } from './car_spec.ts';

Deno.test('catalog: about 150 car-generation-engines, all with a real engine size', () => {
  const s = seedList();
  assert(s.length >= 150, String(s.length));
  for (const c of s) assert(/^\d\.\d$/.test(c.engine), `${c.model} ${c.engine}`);
});

Deno.test('catalog: generation years are sane and nicknames go to review', () => {
  for (const c of CATALOG) for (const g of c.gens) assert(g.from <= g.to && g.from >= 1990 && g.to <= 2026, c.model);
  const rows = aliasRows();
  assertEquals(rows.find((r) => r.alias_norm === 'شاص')?.status, 'review');
  assertEquals(rows.find((r) => r.alias_norm === norm('كامري'))?.status, 'approved');
});

Deno.test('catalog: alias keys use the server normalisation', () => {
  for (const r of aliasRows()) assertEquals(r.alias_norm, norm(r.alias_norm));
});

Deno.test('catalog: no bare-number alias', () => {
  for (const r of aliasRows()) assert(!/^\d+$/.test(r.alias_norm), r.alias_norm);
});
