import assert from "node:assert/strict";
import test from "node:test";
import { day, defaultRules, hour, minute, snapshotFrom, weeklyAlert, weeklyCycle } from "../src/model.ts";

const now = Date.parse("2026-01-07T04:00:00Z");
const high = { kind: "weekly", startsAt: null, usedPercent: 90, resetsAt: now + 4 * day };

test("weekly rules respect reset, freshness, actual duration and quiet hours", () => {
  const rules = { ...defaultRules, quietHours: false };
  assert.equal(weeklyAlert(high, now, now, rules).type, "high");
  assert.equal(weeklyAlert({ ...high, usedPercent: 96 }, now, now, rules).type, "critical");
  assert.equal(weeklyAlert({ ...high, usedPercent: 16, resetsAt: now + 30 * hour }, now, now, rules).type, "low48");
  assert.equal(weeklyAlert({ ...high, usedPercent: 45, resetsAt: now + 20 * hour }, now, now, rules).type, "low24");
  assert.equal(weeklyAlert(high, now - 91 * minute, now, rules), null);
  assert.equal(weeklyAlert({ ...high, resetsAt: now }, now - minute, now, rules), null);
  assert.equal(weeklyCycle({ ...high, startsAt: now - 10 * day }), null);
  assert.equal(weeklyCycle({ ...high, kind: "session" }), null);
  const night = now + 12 * hour;
  assert.equal(weeklyAlert({ ...high, usedPercent: 15, resetsAt: night + 9 * hour }, night, night, defaultRules), null);
  assert.equal(weeklyAlert({ ...high, usedPercent: 99 }, night, night, defaultRules).type, "critical");
});

test("snapshot ingestion strips private fields and rejects duplicate metrics", () => {
  const provider = {
    provider: "codex", attemptedAt: now, fetchedAt: now - 1, windows: [{ ...high, secret: "redact" }],
    planName: "someone@example.test", accessToken: "redact", failureMessage: "redact",
  };
  const report = snapshotFrom({ reportedAt: now, providers: [provider] }, now);
  assert.deepEqual(report.samples[0].windows, [high]);
  assert.doesNotMatch(JSON.stringify(report), /redact|someone@example/);
  assert.equal(snapshotFrom({ reportedAt: now, providers: [{ ...provider, windows: [high, high] }] }, now), null);
  assert.equal(snapshotFrom({ reportedAt: now - 2 * hour, providers: [] }, now), null);
});
