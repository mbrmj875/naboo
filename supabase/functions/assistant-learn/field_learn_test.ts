import { assertEquals } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import { type Alias, parseNameGuesses, resolveName } from './field_learn.ts';

const aliases = new Map<string, Alias>([
  ['سني', { make: 'nissan', model: 'sunny', status: 'approved' }],
  ['النترا', { make: 'hyundai', model: 'elantra', status: 'approved' }],
  ['كامري', { make: 'toyota', model: 'camry', status: 'approved' }],
]);

Deno.test('resolveName: shop spelling with make word or extra word', () => {
  assertEquals(resolveName('نيسان سني', aliases)?.model, 'sunny');
  assertEquals(resolveName('سني', aliases)?.model, 'sunny');
  assertEquals(resolveName('النترا اصلي', aliases)?.model, 'elantra');
  assertEquals(resolveName('تويوتا كامري', aliases)?.make, 'toyota');
  assertEquals(resolveName('سيارة غريبة', aliases), null);
  assertEquals(resolveName('', aliases), null);
});

Deno.test('parseNameGuesses: keeps only clean English make and model', () => {
  const g = parseNameGuesses('{"items":[{"name":"اوبامه","make":"Toyota","model":"Camry"},{"name":"x","make":null,"model":null},{"name":"y","make":"كيا","model":"سيراتو"}]}');
  assertEquals(g, [{ name: 'اوبامه', make: 'toyota', model: 'camry' }]);
  assertEquals(parseNameGuesses('bad'), []);
});
