import { assertEquals } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import {
  decideResend,
  RESEND_DONE_WINDOW_MS,
  RESEND_IN_FLIGHT_WINDOW_MS,
} from './resend_guard.ts';

const NOW = Date.parse('2026-12-16T00:00:00Z');
const ago = (ms: number) => new Date(NOW - ms).toISOString();

Deno.test('no earlier logs → send', () => {
  assertEquals(decideResend([], NOW), 'send');
});

Deno.test('only failures (131042) → send', () => {
  assertEquals(
    decideResend([
      { status: 'failed', provider_message_id: null, created_at: ago(60_000) },
      { status: 'rejected', provider_message_id: null, created_at: ago(3_600_000) },
    ], NOW),
    'send',
  );
});

Deno.test('delivered with a Meta id → already_sent', () => {
  assertEquals(
    decideResend([
      { status: 'delivered', provider_message_id: 'wamid.X', created_at: ago(5 * 60_000) },
    ], NOW),
    'already_sent',
  );
});

Deno.test('sent with no Meta id (settled original) does not count', () => {
  assertEquals(
    decideResend([
      { status: 'sent', provider_message_id: null, created_at: ago(60_000) },
    ], NOW),
    'send',
  );
});

Deno.test('success older than the window → send', () => {
  assertEquals(
    decideResend([
      {
        status: 'read',
        provider_message_id: 'wamid.X',
        created_at: ago(RESEND_DONE_WINDOW_MS + 60_000),
      },
    ], NOW),
    'send',
  );
});

Deno.test('a queued resend from another device seconds ago → in_flight', () => {
  assertEquals(
    decideResend([
      { status: 'queued', provider_message_id: null, created_at: ago(10_000) },
    ], NOW),
    'in_flight',
  );
});

Deno.test('a stale queued row does not hold the card', () => {
  assertEquals(
    decideResend([
      {
        status: 'queued',
        provider_message_id: null,
        created_at: ago(RESEND_IN_FLIGHT_WINDOW_MS + 1_000),
      },
    ], NOW),
    'send',
  );
});

Deno.test('success wins over in-flight', () => {
  assertEquals(
    decideResend([
      { status: 'queued', provider_message_id: null, created_at: ago(5_000) },
      { status: 'sent', provider_message_id: 'wamid.Y', created_at: ago(60_000) },
    ], NOW),
    'already_sent',
  );
});
