import { assert, assertFalse } from 'jsr:@std/assert@1';
import { opsAuthorized, sameSecret } from './auth.ts';

const env = (n: string) => (n === 'OPS_MGMT_TOKEN' ? 'ops-secret' : undefined);
const url = 'https://x.supabase.co/functions/v1/whatsapp-set-display-name';

Deno.test('header tokens are accepted', () => {
  assert(opsAuthorized(new Request(url, { headers: { 'x-ops-token': 'ops-secret' } }), env));
  assert(opsAuthorized(new Request(url, { headers: { authorization: 'Bearer ops-secret' } }), env));
});

Deno.test('a token in the URL is refused', () => {
  assertFalse(opsAuthorized(new Request(`${url}?token=ops-secret`), env));
});

Deno.test('wrong or empty tokens are refused', () => {
  assertFalse(opsAuthorized(new Request(url, { headers: { 'x-ops-token': 'ops-secreT' } }), env));
  assertFalse(opsAuthorized(new Request(url), env));
  assertFalse(opsAuthorized(new Request(url, { headers: { 'x-ops-token': 'x' } }), () => undefined));
});

Deno.test('sameSecret compares whole strings', () => {
  assert(sameSecret('abc', 'abc'));
  assertFalse(sameSecret('abc', 'abcd'));
  assertFalse(sameSecret('abd', 'abc'));
});
