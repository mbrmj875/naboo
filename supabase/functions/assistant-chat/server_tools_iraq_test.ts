import { assert, assertEquals } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import { runServerTool } from './server_tools.ts';

/** قاعدة مزيّفة صغيرة: صفوف الدليل + ملف السيارة + إحصاء المحلات. */
function fakeDb(profile: Record<string, unknown> | null, stats: unknown) {
  const specs = [
    { id: 1, make: 'nissan', model: 'altima', year_from: 2019, year_to: 2024, engine: '2.5', oil_capacity_l: 4.7, viscosity_primary: '0W-20',
      oil_filter_refs: ['15208-9E01B'], notes: 'official:US', confidence: 'verified', locked: true, hits: 0, sources: [], fluids: { atf: { type: 'NS-3' } } },
    { id: 2, make: 'nissan', model: 'altima', year_from: 2019, year_to: 2024, engine: '2.0', oil_capacity_l: 5.1, viscosity_primary: '0W-20',
      oil_filter_refs: [], notes: 'official:US', confidence: 'verified', locked: true, hits: 0, sources: [], fluids: { atf: { type: 'NS-3' } } },
  ];
  const calls: { rpc?: Record<string, unknown>; upsert?: Record<string, unknown> } = {};
  const from = (table: string) => {
    let data: Record<string, unknown>[] = table === 'assistant_car_specs' ? specs : table === 'assistant_vehicle_profile' && profile ? [profile] : [];
    const api: Record<string, unknown> = {
      select: () => api,
      eq: (k: string, v: unknown) => (table === 'assistant_vehicle_profile' ? api : ((data = data.filter((r) => r[k] === v)), api)),
      lte: (k: string, v: number) => ((data = data.filter((r) => Number(r[k]) <= v)), api),
      gte: (k: string, v: number) => ((data = data.filter((r) => Number(r[k]) >= v)), api),
      order: () => api,
      limit: () => Promise.resolve({ data }),
      maybeSingle: () => Promise.resolve({ data: data[0] ?? null }),
      update: () => ({ eq: () => Promise.resolve({}) }),
      upsert: (row: Record<string, unknown>) => ((calls.upsert = row), Promise.resolve({ error: null })),
    };
    return api;
  };
  const rpc = (_n: string, args: Record<string, unknown>) => ((calls.rpc = args), Promise.resolve({ data: stats }));
  return { ctx: { admin: { from, rpc } as never, tenantId: 't1', userId: 'u', roleKey: 'owner', routeId: null }, calls };
}

const stats = { cards: 40, shops: 4, liters_median: 4.5, viscosity: [{ v: '5W-30', n: 25, shops: 4 }, { v: '0W-20', n: 10, shops: 2 }],
  odo: { from_km: 200000, cards: 9, shops: 3, viscosity: [{ v: '10W-30', n: 7, shops: 3 }] } };

Deno.test('car_spec Iraq: American import on the American manual, odometer practice after the official oil', async () => {
  const { ctx, calls } = fakeDb(null, stats);
  const r = await runServerTool('car_spec', { make: 'nissan', model: 'altima', year: 2020, engine: '2.5', origin: 'us', odometer_km: 230000 }, ctx);
  const row = (r.result.rows as Record<string, unknown>[])[0];
  assertEquals(row.oil, '0W-20');
  assertEquals(row.oil_note, undefined);
  assertEquals(row.origin, 'وارد أمريكي');
  assertEquals(calls.rpc, { p_make: 'nissan', p_model: 'altima', p_engine: '2.5', p_odo: 230000 });
  const fp = (r.result.extra as Record<string, Record<string, string>>).field_practice;
  assert(fp.shops_viscosity_this_odo.includes('10W-30'));
});

Deno.test('car_spec Iraq: saved profile with a swapped engine and gearbox', async () => {
  const { ctx } = fakeDb({ origin: 'gulf', swapped_engine: '2.0', swapped_gear: 'CVT' }, null);
  const r = await runServerTool('car_spec', { make: 'nissan', model: 'altima', year: 2020, engine: '2.5', vehicle_key: '1N4BL4BV5LC000000' }, ctx);
  const row = (r.result.rows as Record<string, unknown>[])[0];
  assertEquals(row.capacity_l, 5.1); // المكينة المركّبة 2.0 لا الأصلية 2.5
  assert(String(row.engine_swap).includes('2.0'));
  assertEquals(row.gear_oil, undefined);
  assert(String(row.gear_swap).includes('CVT'));
  assert(String(row.oil_note).includes('الخليجي')); // خليجي على دليل أمريكي: التنبيه يبقى
  assertEquals((r.result.extra as Record<string, unknown>).field_practice, undefined);
});

Deno.test('vehicle_profile: saves origin and swaps, rejects a bad origin', async () => {
  const { ctx, calls } = fakeDb(null, null);
  const ok = await runServerTool('vehicle_profile', { vehicle_key: '12345 بغداد', origin: 'us', swapped_engine: '3.5' }, ctx);
  assertEquals(ok.result.ok, true);
  assertEquals(calls.upsert?.origin, 'us');
  assertEquals(calls.upsert?.tenant_id, 't1');
  const bad = await runServerTool('vehicle_profile', { vehicle_key: 'ABC123', origin: 'moon' }, ctx);
  assertEquals(bad.result.ok, false);
});
