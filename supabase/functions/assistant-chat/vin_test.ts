import { assert, assertEquals } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import { checkDigitOk, cleanVin, decodeVin, isVin, offlineDecode, vinYear } from './vin.ts';

Deno.test('cleanVin fixes letters a photo read wrongly', () => {
  assertEquals(cleanVin('4t1bf1fk5cu5I6O27'), '4T1BF1FK5CU516027');
  assert(isVin(cleanVin('JTDBR32E 720 123456')));
  assert(!isVin('4T1BF1FK5CU51602'));
});

Deno.test('model year from the 10th character', () => {
  assertEquals(vinYear('4T1BF1FK5CU000000', 2026), 2012);
  assertEquals(vinYear('KNDPB3AC8F7000000', 2026), 2015);
  assertEquals(vinYear('KNDPB3AC8T7000000', 2026), 2026);
  assertEquals(vinYear('KNDPB3AC8Y7000000', 2026), 2000);
  assertEquals(vinYear('KNDPB3AC877000000', 2026), 2007);
});

Deno.test('check digit (North America)', () => {
  assert(checkDigitOk('1HGCM82633A004352'));
  assert(!checkDigitOk('1HGCM82643A004352'));
});

Deno.test('offline decode knows the maker and country of a Gulf Hilux', () => {
  const d = offlineDecode('MR0FX22G0F1000000');
  assertEquals(d.make, 'toyota');
  assertEquals(d.country, 'تايلاند');
  assertEquals(d.year, 2015);
  assertEquals(d.level, 'partial');
});

function fakeAdmin() {
  const saved: Record<string, unknown>[] = [];
  const admin = {
    from: () => ({
      select: () => ({ eq: () => ({ maybeSingle: () => Promise.resolve({ data: null }) }) }),
      upsert: (row: Record<string, unknown>) => (saved.push(row), Promise.resolve({})),
    }),
  };
  return { admin: admin as never, saved };
}

const nhtsa = (r: Record<string, string>) => (() => Promise.resolve(new Response(JSON.stringify({ Results: [r] })))) as unknown as typeof fetch;

Deno.test('decodeVin: full decode from NHTSA is cached', async () => {
  const { admin, saved } = fakeAdmin();
  const d = await decodeVin('1HGCM82633A004352', {
    admin,
    fetchFn: nhtsa({ Make: 'HONDA', Model: 'Accord', ModelYear: '2003', DisplacementL: '2.4', FuelTypePrimary: 'Gasoline', EngineCylinders: '4' }),
  });
  assertEquals(d?.level, 'full');
  assertEquals(d?.make, 'honda');
  assertEquals(d?.engine, '2.4');
  assertEquals(d?.fuel, 'petrol');
  assertEquals(saved.length, 1);
});

Deno.test('decodeVin: unknown to NHTSA falls back to maker and year', async () => {
  const { admin } = fakeAdmin();
  const d = await decodeVin('MR0FX22G0F1000000', { admin, fetchFn: nhtsa({ Make: '', Model: '' }) });
  assertEquals(d?.level, 'partial');
  assertEquals(d?.make, 'toyota');
});

Deno.test('decodeVin: a US VIN with a bad check digit is not cached', async () => {
  const { admin, saved } = fakeAdmin();
  const d = await decodeVin('1HGCM82643A004352', { admin, fetchFn: nhtsa({ Make: 'HONDA', Model: 'Accord', ModelYear: '2003' }) });
  assertEquals(d?.check_ok, false);
  assertEquals(saved.length, 0);
});
