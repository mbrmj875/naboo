import assert from "node:assert/strict";
import { describe, it } from "node:test";
import {
  activeOccasion,
  applySeasonalAction,
  computeEidUntil,
  DEFAULT_GREETINGS,
  isNewYearPeriod,
  parseAction,
  parseSeasonal,
  type SeasonalConfig,
} from "./seasonal-icon";

/** وقت بتوقيت بغداد (+03:00). */
const bg = (s: string) => new Date(`${s}+03:00`);

function apply(cfg: SeasonalConfig, raw: unknown, now: Date): SeasonalConfig {
  const a = parseAction(raw);
  assert.ok(a, "action parses");
  const r = applySeasonalAction(cfg, a, now);
  assert.ok(r.ok, r.ok ? "" : r.error);
  return r.config;
}

describe("computeEidUntil", () => {
  it("off Tuesday 20:00 → ends midnight Saturday night (Sunday 00:00)", () => {
    // 2027-03-09 ثلاثاء
    assert.equal(
      computeEidUntil(bg("2027-03-09T20:00:00")),
      bg("2027-03-14T00:00:00").toISOString(),
    );
  });
  it("off Wednesday 10:00 → same day is day one", () => {
    assert.equal(
      computeEidUntil(bg("2027-03-10T10:00:00")),
      bg("2027-03-14T00:00:00").toISOString(),
    );
  });
  it("noon boundary: 11:59 same day, 12:00 next day", () => {
    assert.equal(
      computeEidUntil(bg("2027-03-10T11:59:00")),
      bg("2027-03-14T00:00:00").toISOString(),
    );
    assert.equal(
      computeEidUntil(bg("2027-03-10T12:00:00")),
      bg("2027-03-15T00:00:00").toISOString(),
    );
  });
  it("late night after UTC midnight still uses the Baghdad day", () => {
    // 01:30 بغداد = 22:30 UTC من اليوم السابق
    assert.equal(
      computeEidUntil(bg("2027-03-10T01:30:00")),
      bg("2027-03-14T00:00:00").toISOString(),
    );
  });
});

describe("isNewYearPeriod (Baghdad)", () => {
  it("edges", () => {
    assert.equal(isNewYearPeriod(bg("2027-12-24T23:59:59")), false);
    assert.equal(isNewYearPeriod(bg("2027-12-25T00:00:00")), true);
    assert.equal(isNewYearPeriod(bg("2027-12-31T23:59:59")), true);
    assert.equal(isNewYearPeriod(bg("2028-01-01T00:00:00")), true);
    assert.equal(isNewYearPeriod(bg("2028-01-05T23:59:59")), true);
    assert.equal(isNewYearPeriod(bg("2028-01-06T00:00:00")), false);
  });
  it("uses Baghdad, not UTC: 24/12 22:00 UTC is 25/12 01:00 Baghdad", () => {
    assert.equal(isNewYearPeriod(new Date("2027-12-24T22:00:00Z")), true);
  });
});

describe("parseSeasonal", () => {
  it("missing or broken → safe defaults (original icon outside periods)", () => {
    for (const raw of [undefined, null, 5, "x", [], { ramadan: "on" }]) {
      const c = parseSeasonal(raw);
      assert.equal(c.kill, false);
      assert.equal(c.ramadan.on, false);
      assert.equal(c.eid_fitr.until, null);
      assert.equal(c.new_year.enabled, true);
      assert.deepEqual(c.greetings, DEFAULT_GREETINGS);
      assert.equal(activeOccasion(c, bg("2027-06-01T12:00:00")), "default");
    }
  });
  it("bad date string → null", () => {
    assert.equal(parseSeasonal({ eid_fitr: { until: "soon" } }).eid_fitr.until, null);
  });
});

describe("activeOccasion order", () => {
  const base = parseSeasonal({});
  const nyDay = bg("2027-12-28T12:00:00");
  it("kill wins over everything", () => {
    const c = { ...base, kill: true, ramadan: { on: true, changed_at: null } };
    assert.equal(activeOccasion(c, nyDay), "default");
  });
  it("ramadan over eid and new year", () => {
    const c = {
      ...base,
      ramadan: { on: true, changed_at: null },
      eid_fitr: { until: bg("2028-01-01T00:00:00").toISOString() },
    };
    assert.equal(activeOccasion(c, nyDay), "ramadan");
  });
  it("eid over new year, then new year after eid ends", () => {
    const c = { ...base, eid_fitr: { until: bg("2027-12-29T00:00:00").toISOString() } };
    assert.equal(activeOccasion(c, nyDay), "eid_fitr");
    assert.equal(activeOccasion(c, bg("2027-12-29T00:00:00")), "new_year");
  });
  it("new year disabled → original", () => {
    assert.equal(activeOccasion({ ...base, new_year: { enabled: false } }, nyDay), "default");
  });
});

describe("actions", () => {
  const start = parseSeasonal({});
  it("full season: on → off (eid 4 days) → back to original", () => {
    let c = apply(start, { action: "ramadan_on" }, bg("2027-02-08T19:00:00"));
    assert.equal(activeOccasion(c, bg("2027-02-20T10:00:00")), "ramadan");
    c = apply(c, { action: "ramadan_off" }, bg("2027-03-09T20:00:00"));
    assert.equal(c.ramadan.on, false);
    assert.equal(activeOccasion(c, bg("2027-03-09T20:00:01")), "eid_fitr");
    assert.equal(activeOccasion(c, bg("2027-03-13T23:59:59")), "eid_fitr");
    assert.equal(activeOccasion(c, bg("2027-03-14T00:00:00")), "default");
  });
  it("end eid now", () => {
    let c = apply(start, { action: "ramadan_on" }, bg("2027-02-08T19:00:00"));
    c = apply(c, { action: "ramadan_off" }, bg("2027-03-09T20:00:00"));
    const now = bg("2027-03-10T09:00:00");
    c = apply(c, { action: "end_eid" }, now);
    assert.equal(activeOccasion(c, now), "default");
  });
  it("ramadan on during eid cancels eid", () => {
    let c = apply(start, { action: "ramadan_on" }, bg("2027-02-08T19:00:00"));
    c = apply(c, { action: "ramadan_off" }, bg("2027-03-09T20:00:00"));
    c = apply(c, { action: "ramadan_on" }, bg("2027-03-09T20:05:00"));
    assert.equal(c.eid_fitr.until, null);
    c = apply(c, { action: "ramadan_off" }, bg("2027-03-10T20:00:00"));
    assert.equal(c.eid_fitr.until, bg("2027-03-15T00:00:00").toISOString());
  });
  it("refuses double on / off and end eid when no eid", () => {
    const now = bg("2027-02-08T19:00:00");
    assert.equal(applySeasonalAction(start, { action: "ramadan_off" }, now).ok, false);
    assert.equal(applySeasonalAction(start, { action: "end_eid" }, now).ok, false);
    const on = apply(start, { action: "ramadan_on" }, now);
    assert.equal(applySeasonalAction(on, { action: "ramadan_on" }, now).ok, false);
  });
  it("kill and new year toggles", () => {
    const now = bg("2027-12-28T12:00:00");
    let c = apply(start, { action: "kill", enabled: true }, now);
    assert.equal(activeOccasion(c, now), "default");
    c = apply(c, { action: "kill", enabled: false }, now);
    assert.equal(activeOccasion(c, now), "new_year");
    c = apply(c, { action: "new_year", enabled: false }, now);
    assert.equal(activeOccasion(c, now), "default");
  });
  it("greetings: trimmed, capped, empty refused", () => {
    const now = new Date();
    const c = apply(
      start,
      { action: "greetings", greetings: { ramadan: { title: "  رمضان مبارك ", body: "x".repeat(500) } } },
      now,
    );
    assert.equal(c.greetings.ramadan.title, "رمضان مبارك");
    assert.equal(c.greetings.ramadan.body.length, 300);
    assert.deepEqual(c.greetings.eid_fitr, DEFAULT_GREETINGS.eid_fitr);
    const bad = applySeasonalAction(
      start,
      { action: "greetings", greetings: { eid_fitr: { title: "", body: "x" } } },
      now,
    );
    assert.equal(bad.ok, false);
  });
  it("unknown action or bad payload → null", () => {
    assert.equal(parseAction({ action: "delete_all" }), null);
    assert.equal(parseAction({ action: "kill" }), null);
    assert.equal(parseAction(null), null);
  });
});

describe("formatEidEnd", () => {
  it("midnight end shows the last day, not the next day at 00:00", async () => {
    const { formatEidEnd } = await import("./seasonal-icon");
    const s = formatEidEnd(bg("2026-12-22T00:00:00").toISOString());
    assert.match(s, /آخر يوم/);
    assert.match(s, /21/);
    assert.doesNotMatch(s, /22/);
  });
});
