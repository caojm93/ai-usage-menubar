export const minute = 60_000;
export const hour = 60 * minute;
export const day = 24 * hour;

export const providers = [
  "claude", "codex", "cursor", "antigravity", "gemini", "copilot",
  "devin", "grok", "kiro", "zai", "commandCode", "tokenHarbor",
];
export const providerNames: Record<string, string> = {
  claude: "Claude Code", codex: "Codex", cursor: "Cursor", antigravity: "Antigravity",
  gemini: "Gemini", copilot: "GitHub Copilot", devin: "Devin", grok: "Grok",
  kiro: "Kiro", zai: "Z.ai", commandCode: "Command Code", tokenHarbor: "Token Harbor",
};
const quotaKinds = [
  "session", "weekly", "daily", "sonnet", "fable", "sparkSession", "sparkWeekly",
  "totalUsage", "autoUsage", "apiUsage", "credits", "chat", "completions",
  "claudePool", "claudePoolWeekly", "argonWeekly", "webSearches", "freeTrial",
];
const weeklyKinds = new Set([
  "weekly", "sonnet", "fable", "sparkWeekly", "claudePoolWeekly", "argonWeekly",
]);
const failures = ["authentication", "transient", "rateLimited", "invalidResponse", "storage"];
export const roles = ["collector", "viewer", "hybrid"] as const;
export type Role = typeof roles[number];

export interface Quota {
  kind: string;
  usedPercent: number;
  startsAt: number | null;
  resetsAt: number | null;
}

type Billing =
  | { kind: "bounded"; usedAmount: number; limitAmount: number; currencyCode: string }
  | { kind: "unbounded"; usedAmount: number; currencyCode: string }
  | { kind: "credits"; remainingCredits: number; usdValue: number };

export interface ProviderSample {
  provider: string;
  attemptedAt: number;
  fetchedAt: number | null;
  failure: string | null;
  windows: Quota[];
  billing: Billing | null;
  resets: { availableCount: number; expirations: number[] } | null;
}

export const defaultRules = {
  timeZone: "Asia/Shanghai",
  quietHours: true,
  highUsed: 85,
  criticalUsed: 95,
  highLead: 25,
  low48: 35,
  low24: 60,
  highEnabled: true,
  lowEnabled: true,
  healthEnabled: true,
};
export type Rules = typeof defaultRules;

export const record = (value: unknown): Record<string, unknown> | null =>
  value !== null && typeof value === "object" && !Array.isArray(value)
    ? value as Record<string, unknown> : null;

const numberIn = (value: unknown, min: number, max: number): value is number =>
  typeof value === "number" && Number.isFinite(value) && value >= min && value <= max;

const timestamp = (value: unknown) =>
  numberIn(value, 0, 8.64e15) && Number.isSafeInteger(value) ? value : null;

function billingFrom(value: unknown): Billing | null {
  const item = record(value);
  if (!item) return null;
  if (item.kind === "credits" && numberIn(item.remainingCredits, 0, 1e12) &&
      Number.isInteger(item.remainingCredits) && numberIn(item.usdValue, 0, 1e12)) {
    return { kind: item.kind, remainingCredits: item.remainingCredits, usdValue: item.usdValue };
  }
  const { kind, usedAmount, limitAmount, currencyCode } = item;
  if (typeof currencyCode !== "string" || !/^[A-Z]{3}$/.test(currencyCode) ||
      !numberIn(usedAmount, 0, 1e12)) return null;
  if (kind === "unbounded") return { kind, usedAmount, currencyCode };
  if (kind === "bounded" && numberIn(limitAmount, 0, 1e12)) {
    return { kind, usedAmount, limitAmount, currencyCode };
  }
  return null;
}

export function snapshotFrom(input: unknown, now: number) {
  const value = record(input);
  const reportedAt = timestamp(value?.reportedAt);
  if (!value || reportedAt === null || reportedAt > now + 2 * minute || reportedAt < now - hour ||
      !Array.isArray(value.providers) || value.providers.length > providers.length) return null;

  const samples: ProviderSample[] = [];
  for (const raw of value.providers) {
    const sample = record(raw);
    if (!sample || typeof sample.provider !== "string" || !providers.includes(sample.provider) ||
        samples.some(item => item.provider === sample.provider)) return null;
    const attemptedAt = timestamp(sample.attemptedAt);
    const fetchedAt = timestamp(sample.fetchedAt);
    const failure = sample.failure ?? null;
    if (attemptedAt === null || attemptedAt > reportedAt ||
        (fetchedAt !== null && fetchedAt > attemptedAt) ||
        (failure !== null && (typeof failure !== "string" || !failures.includes(failure))) ||
        (fetchedAt === null && failure === null) ||
        !Array.isArray(sample.windows) || sample.windows.length > quotaKinds.length) return null;

    const windows: Quota[] = [];
    for (const rawWindow of sample.windows) {
      const window = record(rawWindow);
      if (!window || fetchedAt === null || typeof window.kind !== "string" || !quotaKinds.includes(window.kind) ||
          windows.some(item => item.kind === window.kind) || !numberIn(window.usedPercent, -1000, 1e6)) return null;
      windows.push({
        kind: window.kind, usedPercent: window.usedPercent,
        startsAt: timestamp(window.startsAt), resetsAt: timestamp(window.resetsAt),
      });
    }
    const resets = record(sample.resets);
    samples.push({
      provider: sample.provider, attemptedAt, fetchedAt, failure, windows,
      billing: fetchedAt === null ? null : billingFrom(sample.billing),
      resets: fetchedAt !== null && resets && numberIn(resets.availableCount, 0, 1e6) &&
        Number.isInteger(resets.availableCount) && Array.isArray(resets.expirations)
        ? {
            availableCount: resets.availableCount,
            expirations: resets.expirations.slice(0, 100).flatMap(value => timestamp(value) ?? []),
          }
        : null,
    });
  }
  return { reportedAt, samples };
}

export function rulesFrom(input: unknown): Rules | null {
  const rule = record(input);
  if (!rule || typeof rule.timeZone !== "string" || rule.timeZone.length > 80 ||
      !numberIn(rule.highUsed, 1, 100) || !numberIn(rule.criticalUsed, rule.highUsed, 100) ||
      !numberIn(rule.highLead, 1, 100) || !numberIn(rule.low48, 0, 100) ||
      !numberIn(rule.low24, rule.low48, 100) || typeof rule.quietHours !== "boolean" ||
      typeof rule.highEnabled !== "boolean" || typeof rule.lowEnabled !== "boolean" ||
      typeof rule.healthEnabled !== "boolean") return null;
  try {
    new Intl.DateTimeFormat("en", { timeZone: rule.timeZone }).format();
  } catch {
    return null;
  }
  return {
    timeZone: rule.timeZone, quietHours: rule.quietHours, highUsed: rule.highUsed,
    criticalUsed: rule.criticalUsed, highLead: rule.highLead, low48: rule.low48,
    low24: rule.low24, highEnabled: rule.highEnabled, lowEnabled: rule.lowEnabled,
    healthEnabled: rule.healthEnabled,
  };
}

export function weeklyCycle(quota: Quota) {
  if (!weeklyKinds.has(quota.kind) || !quota.resetsAt) return null;
  const start = quota.startsAt ?? quota.resetsAt - 7 * day;
  const length = quota.resetsAt - start;
  // Some providers call any multi-day window "weekly". Use the actual duration when available.
  return length >= 6 * day && length <= 8 * day ? { start, end: quota.resetsAt, length } : null;
}

export function quietNow(now: number, rule: Rules): boolean {
  if (!rule.quietHours) return false;
  const local = new Intl.DateTimeFormat("en-GB", {
    timeZone: rule.timeZone, hour: "2-digit", minute: "2-digit", hourCycle: "h23",
  }).format(now);
  return local < "09:30" || local >= "21:30";
}

export function weeklyAlert(quota: Quota, sampledAt: number, now: number, rule: Rules) {
  const cycle = weeklyCycle(quota);
  if (!cycle || sampledAt < cycle.start || sampledAt >= cycle.end ||
      now >= cycle.end || sampledAt < now - 90 * minute) return null;
  const remaining = cycle.end - now;
  const progress = (sampledAt - cycle.start) / cycle.length;
  const used = quota.usedPercent;
  if (rule.highEnabled) {
    if (used >= rule.criticalUsed) return { type: "critical", cycle: cycle.end };
    if ((remaining > day && used >= rule.highUsed) ||
        (progress >= 0.15 && used > progress * 100 + rule.highLead)) {
      return { type: "high", cycle: cycle.end };
    }
  }
  if (rule.lowEnabled && remaining <= 2 * day && !quietNow(now, rule)) {
    if (remaining <= day) return used < rule.low24 ? { type: "low24", cycle: cycle.end } : null;
    if (used < rule.low48) return { type: "low48", cycle: cycle.end };
  }
  return null;
}
