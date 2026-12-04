import { assert, assertEquals } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import { allowedAlt, capacityRange, carSpec, grade, UNOFFICIAL_NOTES, isOfficial, normMake, normViscosity, intervalNote, officialNote, parseFacts, pickFilterRefs } from './car_spec.ts';
import { parseWebSources } from '../_shared/llm.ts';

const toyota = 'https://www.toyota.com/owners/manual';
const a = 'https://www.oilfinder.com/corolla';
const b = 'https://partsouq.com/x';

Deno.test('normalization: Arabic make names and viscosity forms', () => {
  assertEquals(normMake('تويوتا'), 'toyota');
  assertEquals(normMake('هيونداي'), 'hyundai');
  assertEquals(normViscosity('0w20'), '0W-20');
  assertEquals(normViscosity('SAE 5W-30'), '5W-30');
  assert(isOfficial(toyota, 'toyota'));
  assert(!isOfficial(a, 'toyota'));
});

Deno.test('grade: one official source is enough', () => {
  const f = { capacity_l: 4.2, viscosity_primary: '0W-20', per_source: [{ url: toyota, capacity_l: 4.2, viscosity: '0W-20' }] };
  assertEquals(grade(f, [], 'toyota'), 'verified');
});

Deno.test('grade: two unofficial domains agreeing = single_source only (verified needs the maker)', () => {
  const f = {
    capacity_l: 4.2,
    viscosity_primary: '0W-20',
    per_source: [{ url: a, capacity_l: 4.2, viscosity: '0W-20' }, { url: b, capacity_l: 4.1, viscosity: '0w20' }],
  };
  assertEquals(grade(f, [], 'toyota'), 'single_source');
});

Deno.test('grade: same domain twice is still one source', () => {
  const f = {
    capacity_l: 4.2,
    viscosity_primary: '0W-20',
    per_source: [{ url: a, capacity_l: 4.2 }, { url: 'https://shop.oilfinder.com/y', capacity_l: 4.2 }],
  };
  assertEquals(grade(f, [], 'toyota'), 'single_source');
});

Deno.test('grade: conflicting sources are not saved', () => {
  const f = {
    capacity_l: 4.2,
    viscosity_primary: '0W-20',
    per_source: [{ url: a, capacity_l: 4.2, viscosity: '0W-20' }, { url: b, capacity_l: 4.8, viscosity: '5W-30' }],
  };
  assertEquals(grade(f, [], 'toyota'), 'unverified');
  assertEquals(grade({ viscosity_primary: '0W-20' }, [], 'toyota'), 'unverified');
});

Deno.test('parseFacts reads the first JSON object and drops junk', () => {
  const f = parseFacts('ok {"capacity_l": "4.2", "viscosity_primary": "0w20", "filter_refs": ["04152-YZZA6"], "per_source": [{"url": "https://x.com", "capacity_l": 4.2}]} end');
  assertEquals(f?.capacity_l, 4.2);
  assertEquals(f?.viscosity_primary, '0W-20');
  assertEquals(f?.filter_refs, ['04152-YZZA6']);
  assertEquals(parseFacts('no json'), null);
});

Deno.test('web sources are read from server_tool_calls whatever the nesting', () => {
  const s = parseWebSources([{ type: 'deepseek_web_search', calls: [{ query: 'q', sources: [{ url: a, title: 'A' }, { link: b, name: 'B' }, { url: 'ftp://x' }] }] }]);
  assertEquals(s.map((x) => x.url), [a, b]);
});

/** قاعدة وهمية بقدر ما يستعمله carSpec. */
function fakeAdmin(rows: Record<string, unknown>[], aliases: Record<string, unknown>[] = [], facts: Record<string, unknown>[] = []) {
  const writes: { op: string; row: Record<string, unknown> }[] = [];
  const q = (table: string) => {
    let data: Record<string, unknown>[] = table === 'assistant_car_specs' ? rows : table === 'assistant_car_aliases' ? aliases : table === 'assistant_field_facts' ? facts : [];
    const api: Record<string, unknown> = {
      select: () => api,
      eq: (k: string, v: unknown) => ((data = data.filter((r) => r[k] === v)), api),
      lte: (k: string, v: number) => ((data = data.filter((r) => Number(r[k]) <= v)), api),
      gte: (k: string, v: number) => ((data = data.filter((r) => Number(r[k]) >= v)), api),
      like: (k: string, v: string) => ((data = data.filter((r) => String(r[k] ?? '').startsWith(v.replace('%', '')))), api),
      order: () => api,
      limit: () => Promise.resolve({ data }),
      maybeSingle: () => Promise.resolve({ data: data[0] ?? null }),
      update: (row: Record<string, unknown>) => (writes.push({ op: 'update', row }), { eq: () => Promise.resolve({}) }),
      insert: (row: Record<string, unknown>) => (writes.push({ op: 'insert', row }), Promise.resolve({})),
    };
    return api;
  };
  return { admin: { from: q } as never, writes };
}

const searchResult = (text: string, sources = [{ url: toyota, title: 'Toyota' }]) => () =>
  Promise.resolve({ text, toolCalls: [], finish: 'stop', usage: { miss: 100, hit: 0, out: 50 }, model: 'm', sources });

Deno.test('car_spec: a verified row in the guide answers without search', async () => {
  const { admin, writes } = fakeAdmin([
    { id: 1, make: 'toyota', model: 'corolla', year_from: 2014, year_to: 2018, oil_capacity_l: 4.2, viscosity_primary: '0W-20', confidence: 'verified', hits: 3, sources: [], fluids: { brake: { type: 'DOT 3' } } },
  ]);
  let searched = false;
  const r = await carSpec({ make: 'تويوتا', model: 'Corolla', year: 2015 }, {
    admin,
    search: () => ((searched = true), searchResult('{}')()),
  });
  assert(!searched);
  assertEquals(r.usedWeb, false);
  assertEquals((r.result.rows as Record<string, unknown>[])[0].capacity_l, 4.2);
  assertEquals(writes[0].row.hits, 4);
});

Deno.test('car_spec: a new car is searched, graded and saved', async () => {
  const { admin, writes } = fakeAdmin([]);
  const r = await carSpec({ make: 'toyota', model: 'camry', year: 2019 }, {
    admin,
    search: searchResult(`{"capacity_l": 4.8, "viscosity_primary": "0W-20", "per_source": [{"url": "${toyota}", "capacity_l": 4.8, "viscosity": "0W-20"}]}`),
  });
  assertEquals(r.usedWeb, true);
  assertEquals(writes[0].op, 'insert');
  assertEquals(writes[0].row.confidence, 'verified');
  assertEquals((r.result.rows as Record<string, unknown>[])[0].confidence, 'verified');
});

Deno.test('car_spec: conflicting sources show no numbers and save nothing', async () => {
  const { admin, writes } = fakeAdmin([]);
  const r = await carSpec({ make: 'kia', model: 'sportage', year: 2017 }, {
    admin,
    search: searchResult(`{"capacity_l": 4.0, "viscosity_primary": "5W-30", "per_source": [{"url": "${a}", "capacity_l": 4.0}, {"url": "${b}", "capacity_l": 4.8}]}`, []),
  });
  assertEquals(writes.length, 0);
  assertEquals((r.result.rows as unknown[]).length, 0);
  assertEquals((r.result.extra as Record<string, unknown>).confidence, 'unverified');
});

Deno.test('keep-alive lines before the JSON body are ignored', async () => {
  const { parseChatJson } = await import('../_shared/llm.ts');
  assertEquals(parseChatJson(': keep-alive\n\n: keep-alive\n{"choices":[1]}')?.choices, [1]);
  assertEquals(parseChatJson('<html>'), null);
});

Deno.test('grade: a clear majority over one dissenting site goes to review, never verified', () => {
  const c = 'https://www.repco.com.au/x';
  const f = {
    capacity_l: 4.2,
    viscosity_primary: '0W-20',
    per_source: [
      { url: 'https://choise.ravenol.com/x', capacity_l: 4.7, viscosity: '5W-20' },
      { url: c, capacity_l: 4.2, viscosity: '0W-20' },
      { url: b, capacity_l: 4.2, viscosity: '0W-20' },
    ],
  };
  assertEquals(grade(f, [], 'toyota'), 'single_source');
  // اثنان ضد اثنين: متعارض.
  f.per_source.push({ url: 'https://shop.other.com/y', capacity_l: 4.8, viscosity: '5W-30' });
  assertEquals(grade(f, [], 'toyota'), 'unverified');
});

Deno.test('car_spec: a trusted row without fluids is searched once, oil kept, fluids added', async () => {
  const { admin, writes } = fakeAdmin([
    { id: 7, make: 'toyota', model: 'camry', year_from: 2012, year_to: 2017, engine: '2.5', oil_capacity_l: 4.4, viscosity_primary: '0W-20', confidence: 'verified', locked: true, hits: 1, sources: [] },
  ]);
  const r = await carSpec({ make: 'تويوتا', model: 'camry', year: 2014, engine: '2.5L' }, {
    admin,
    search: searchResult(`{"capacity_l": 4.6, "viscosity_primary": "0W-20", "fluids": {"atf": {"type": "Toyota ATF WS", "capacity_l": 3.5}, "brake": {"type": "DOT 3"}, "coolant": {"type": "Toyota SLLC", "color": "وردي"}}, "per_source": [{"url": "${toyota}", "capacity_l": 4.6, "viscosity": "0W-20"}]}`),
  });
  const row = (r.result.rows as Record<string, unknown>[])[0];
  assertEquals(row.capacity_l, 4.4); // المقفول لا يتغيّر
  assertEquals(row.gear_oil, 'Toyota ATF WS'); // بلا دليل رسمي: النوع فقط بلا كمية
  assertEquals(row.fluids_note, UNOFFICIAL_NOTES.fluids_note);
  assertEquals(row.brake_fluid, 'DOT 3');
  assertEquals(row.coolant, 'Toyota SLLC — وردي');
  assertEquals(writes[0].op, 'update');
  assert(!('oil_capacity_l' in writes[0].row));
});

Deno.test('car_spec: the engine is part of the key (no 3.6 answer for a 5.7)', async () => {
  const { admin, writes } = fakeAdmin([
    { id: 9, make: 'chrysler', model: '300', year_from: 2011, year_to: 2020, engine: '3.6', oil_capacity_l: 5.6, viscosity_primary: '0W-20', confidence: 'verified', hits: 2, sources: [], fluids: {} },
  ]);
  let searched = false;
  await carSpec({ make: 'كرايسلر', model: '300', year: 2015, engine: '5.7 HEMI' }, {
    admin,
    search: () => ((searched = true), searchResult(`{"capacity_l": 6.6, "viscosity_primary": "5W-20", "per_source": [{"url": "https://www.mopar.com/x", "capacity_l": 6.6, "viscosity": "5W-20"}]}`)()),
  });
  assert(searched);
  assertEquals(writes[0].op, 'insert');
  assertEquals(writes[0].row.engine, '5.7');
  assertEquals(writes[0].row.make, 'chrysler');
});

Deno.test('normEngine reads displacement in any spelling', async () => {
  const { normEngine } = await import('./car_spec.ts');
  assertEquals(normEngine('2.5L 4cyl'), '2.5');
  assertEquals(normEngine('2500cc'), '2.5');
  assertEquals(normEngine('3,6'), '3.6');
  assertEquals(normEngine('V6'), null);
});

Deno.test('car_spec: trusted oil kept and fluids saved even when the oil sources now disagree', async () => {
  const { admin, writes } = fakeAdmin([
    { id: 3, make: 'toyota', model: 'avalon', year_from: 2013, year_to: 2018, engine: '3.5', oil_capacity_l: 6.1, viscosity_primary: '0W-20', confidence: 'verified', hits: 1, sources: [] },
  ]);
  const r = await carSpec({ make: 'toyota', model: 'avalon', year: 2016, engine: '3.5' }, {
    admin,
    search: searchResult(`{"capacity_l": 6.4, "viscosity_primary": "0W-20", "fluids": {"brake": {"type": "DOT 3"}}, "per_source": [{"url": "${a}", "capacity_l": 6.4}, {"url": "${b}", "capacity_l": 5.7}]}`, []),
  });
  const row = (r.result.rows as Record<string, unknown>[])[0];
  assertEquals(row.capacity_l, 6.1);
  assertEquals(row.brake_fluid, 'DOT 3');
  assertEquals(writes[0].row.fluids, { brake: { type: 'DOT 3' } });
});

Deno.test('car_spec: an approved generation nickname sets model and years', async () => {
  const { admin } = fakeAdmin(
    [{ id: 5, make: 'toyota', model: 'land cruiser 70', year_from: 2007, year_to: 2024, engine: '4.0', oil_capacity_l: 7.4, viscosity_primary: '5W-30', confidence: 'verified', hits: 0, sources: [], fluids: {} }],
    [{ alias_norm: 'شاص', make: 'toyota', model: 'land cruiser 70', year_from: 2007, year_to: 2024, status: 'approved' }],
  );
  const r = await carSpec({ make: 'toyota', model: 'pickup', nickname: 'شاص' }, { admin, noRefresh: true });
  assertEquals((r.result.rows as Record<string, unknown>[])[0].capacity_l, 7.4);
});

Deno.test('car_spec: a nickname still in review is ignored', async () => {
  const { admin } = fakeAdmin(
    [{ id: 5, make: 'toyota', model: 'land cruiser 70', year_from: 2007, year_to: 2024, engine: '4.0', oil_capacity_l: 7.4, viscosity_primary: '5W-30', confidence: 'verified', hits: 0, sources: [], fluids: {} }],
    [{ alias_norm: 'شاص', make: 'toyota', model: 'land cruiser 70', year_from: 2007, year_to: 2024, status: 'review' }],
  );
  let searched = false;
  await carSpec({ make: 'toyota', model: 'hilux', nickname: 'شاص' }, { admin, search: () => ((searched = true), searchResult('{}')()) });
  assert(searched); // ذهب لموديل hilux لا للشاص
});

Deno.test('isOfficial: the maker must be a whole domain label, not part of a forum name', () => {
  assert(isOfficial('https://assets.sia.toyota.com/publications/en/om-s/X.pdf', 'toyota'));
  assert(isOfficial('https://www.toyota.ca/content/dam/x.pdf', 'toyota'));
  assert(isOfficial('https://ownersmanual.kia.com/full_pdf/BD/2021/en_RG', 'kia'));
  assert(isOfficial('https://www.nissanusa.com/content/dam/x.pdf', 'nissan'));
  assert(!isOfficial('https://www.toyotanation.com/threads/oil', 'toyota'));
  assert(!isOfficial('https://kiaforums.example/x', 'kia'));
});

Deno.test('officialNote: US manual rows warn that viscosity is American', () => {
  assertEquals(officialNote('official:ME').source, 'دليل المالك الرسمي (الشرق الأوسط)');
  assert(officialNote('official:US').oil_note.includes('الدليل الأمريكي'));
  assert(officialNote('official:INTL x').source.includes('غير خليجي'));
  assertEquals(officialNote('from guide'), {});
});

Deno.test('pickFilterRefs: only numbers two linked pages agree on', () => {
  const r = pickFilterRefs(JSON.stringify({ per_source: [
    { url: 'https://a.com/x', refs: ['26300-35505', 'PH6607', '12811', '9091510001'] },
    { url: 'https://b.com/y', refs: ['26300 35505', 'oil filter for elantra', 'PH6607', '12811'] },
    { url: 'no-link', refs: ['C-1809', '9091510001'] },
  ] }));
  assertEquals(r.refs, ['26300-35505', 'PH6607']);
  assertEquals(r.urls, ['https://a.com/x', 'https://b.com/y']);
  assertEquals(pickFilterRefs('no json').refs, []);
});

Deno.test('car_spec: a recent single-source row with fluids answers without a new search', async () => {
  const fake = fakeAdmin([
    { id: 4, make: 'kia', model: 'rio', year_from: 2018, year_to: 2023, engine: '1.4', oil_capacity_l: 3.3, viscosity_primary: '5W-30', confidence: 'single_source', hits: 0, sources: [], fluids: { brake: { type: 'DOT 4' } }, updated_at: new Date().toISOString() },
  ]);
  let searched = false;
  const r = await carSpec({ make: 'kia', model: 'rio', year: 2020, engine: '1.4' }, { admin: fake.admin, search: () => { searched = true; throw new Error('no'); } });
  assertEquals(searched, false);
  assertEquals((r.result.rows as Record<string, unknown>[])[0].confidence, 'single_source');
});

Deno.test('intervalNote: the severe-use interval is explained', () => {
  const n = intervalNote('official:ME Smartstream | الفترة العادية 15000 كم، والقاسية (حر وغبار) 7500 كم');
  assertEquals(n.interval_note, 'رسمي من الدليل: كل 15000 كم بالاستعمال العادي، وكل 7500 كم بالاستعمال القاسي (طرق ترابية أو غبار أو حر شديد أو مشاوير قصيرة). اذكر الاثنين ولا تختر عن العامل');
  assertEquals(intervalNote('official:US'), {});
});

Deno.test('بلا دليل رسمي: السعة مدى بين المصدر والمحلات، والرسمي يبقى رقماً', () => {
  assertEquals(capacityRange({ capacity_l: 3 }, 3.2), '3.0–3.2 لتر (غير مؤكد)، املأ لحد علامة العصا');
  assertEquals(capacityRange({ capacity_l: 4.2 }, 4.25), 'حوالي 4.2 لتر (غير مؤكد)، املأ لحد علامة العصا');
  assertEquals(capacityRange({ capacity_l: 3.5 }, null), 'حوالي 3.5 لتر (غير مؤكد)، املأ لحد علامة العصا');
  assertEquals(capacityRange({ capacity_l: 6.1, source: 'دليل المالك الرسمي (الشرق الأوسط)' }, 6.5), undefined);
});

Deno.test('كل اللزوجات المسموحة في الدليل تظهر بديلاً (لاندكروزر 300: 5W-20 و5W-30 و10W-30)', () => {
  assertEquals(allowedAlt({ viscosity_primary: '0W-20', viscosity_alt: '5W-20', notes: 'official:ME V35A-FTS engine | لزوجات مسموحة أيضاً في الدليل: 5W-30, 10W-30' }), '5W-20، 5W-30، 10W-30');
  assertEquals(allowedAlt({ viscosity_primary: '5W-30', viscosity_alt: null, notes: 'x' }), undefined);
});

Deno.test('capacityGap: فرق 0.7 لتر فأكثر فقط', async () => {
  const { capacityGap } = await import('./car_spec.ts');
  assert(capacityGap(4.1, 3.3)?.includes('فرق كبير'));
  assertEquals(capacityGap(5.6, 5.8), undefined);
  assertEquals(capacityGap(undefined, 3.3), undefined);
});

Deno.test('car_spec: صني 2022 «1.5» يأخذ الصف الرسمي 1.6 مع تنبيه ولا يبحث', async () => {
  const { admin } = fakeAdmin([
    { id: 9, make: 'nissan', model: 'sunny', year_from: 2020, year_to: 2025, engine: '1.6', oil_capacity_l: 4.1, viscosity_primary: '0W-20', confidence: 'verified', locked: true, hits: 0, sources: [], notes: 'official:US 1.6', fluids: { brake: { type: 'DOT 3' } } },
  ]);
  let searched = false;
  const r = await carSpec({ make: 'nissan', model: 'sunny', year: 2022, engine: '1.5' }, { admin, search: () => ((searched = true), searchResult('{}')()) });
  const row = (r.result.rows as Record<string, unknown>[])[0];
  assert(!searched);
  assertEquals(row.capacity_l, undefined);
  assertEquals(row.capacity_if_engine, '4.1 لتر إذا كان المحرك 1.6');
  assert(String(row.engine_note).includes('1.6 لو 1.5'));
});

Deno.test('car_spec: تاهو 2018 بلا محرك، 5.3 و6.2 بنفس الزيت: الجواب للمحركين بلا سؤال', async () => {
  const base = { make: 'chevrolet', model: 'tahoe', year_from: 2015, year_to: 2020, oil_capacity_l: 7.6, viscosity_primary: '0W-20', confidence: 'verified', locked: true, hits: 0, sources: [], notes: 'official:US', fluids: { brake: { type: 'DOT 3' } } };
  const { admin } = fakeAdmin([{ ...base, id: 1, engine: '5.3' }, { ...base, id: 2, engine: '6.2' }]);
  const r = await carSpec({ make: 'chevrolet', model: 'tahoe', year: 2018 }, { admin, search: searchResult('{}') });
  const row = (r.result.rows as Record<string, unknown>[])[0];
  assertEquals(row.same_all_engines, 'نفس الزيت والكمية لمحركات 5.3 و6.2');
  assertEquals((r.result.extra as Record<string, unknown>)?.other_engines, undefined);
});

Deno.test('car_spec: سبورتاج 2023 بلا محرك يبدأ بالمحرك الأشيع في بطاقات المحلات', async () => {
  const base = { make: 'kia', model: 'sportage', year_from: 2023, year_to: 2023, viscosity_primary: '5W-30', confidence: 'verified', locked: true, sources: [], notes: 'official:ME', fluids: { brake: { type: 'DOT 4' } } };
  const facts = [2023, 2024, 2022].map((y) => ({ make: 'kia', model: 'sportage', year: y, engine: '2.0' })).concat([{ make: 'kia', model: 'sportage', year: 2023, engine: '1.6' }]);
  const { admin } = fakeAdmin([{ ...base, id: 1, engine: '1.6', oil_capacity_l: 4.8, hits: 9 }, { ...base, id: 2, engine: '2.0', oil_capacity_l: 4.3, hits: 0 }], [], facts);
  const r = await carSpec({ make: 'kia', model: 'sportage', year: 2023 }, { admin, search: searchResult('{}') });
  const row = (r.result.rows as Record<string, unknown>[])[0];
  assertEquals(row.capacity_l, 4.3);
  assert(String(row.engine_pick).includes('2.0'));
  assertEquals(row.other_engines_capacity, 'لو محركها غير 2.0 فالكمية تختلف: 1.6: 4.8 لتر');
});

Deno.test('car_spec: إلنترا 2014 بلا محرك ينبّه أن 1.6 الشائع في المحلات لا يغطيه الدليل', async () => {
  const base = { make: 'hyundai', model: 'elantra', year_from: 2011, year_to: 2016, oil_capacity_l: 4.0, viscosity_primary: '5W-20', confidence: 'verified', locked: true, hits: 0, sources: [], notes: 'official:US', fluids: { brake: { type: 'DOT 3' } } };
  const facts = [2013, 2014, 2015, 2014].map((y) => ({ make: 'hyundai', model: 'elantra', year: y, engine: '1.6' })).concat([{ make: 'hyundai', model: 'elantra', year: 2014, engine: '1.8' }]);
  const { admin } = fakeAdmin([{ ...base, id: 1, engine: '1.8' }, { ...base, id: 2, engine: '2.0' }], [], facts);
  const r = await carSpec({ make: 'hyundai', model: 'elantra', year: 2014 }, { admin, search: searchResult('{}') });
  const row = (r.result.rows as Record<string, unknown>[])[0];
  assert(String(row.unlisted_engine).includes('1.6'));
  assert(row.same_all_engines);
});
