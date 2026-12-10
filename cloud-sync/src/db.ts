import { day, hour, minute, weeklyCycle, type ProviderSample, type Role, type Rules } from "./model.ts";

export interface Env {
  DB: D1Database;
  ASSETS: Fetcher;
  AUTH_LIMIT: RateLimit;
  SYNC_ACCOUNTS?: string;
  VAPID_PUBLIC_KEY?: string;
  VAPID_PRIVATE_KEY?: string;
  VAPID_SUBJECT?: string;
}

export interface Device {
  id: string;
  account_id: string;
  name: string;
  role: Role;
  created_at: number;
  last_seen_at: number | null;
  signed_out_at: number | null;
  token_hash: string;
}

export interface StoredAlert {
  id: number;
  account_id: string;
  device_id: string;
  device_name: string;
  provider: string;
  kind: string;
  type: string;
  cycle: number;
  used_percent: number | null;
  created_at: number;
}

export function legacyAccounts(env: Env): Record<string, string> {
  const entries = JSON.parse(env.SYNC_ACCOUNTS || "{}");
  return Object.fromEntries(Object.entries(entries).filter(([email, digest]) =>
    /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email) &&
    typeof digest === "string" && /^[a-f0-9]{64}$/.test(digest),
  )) as Record<string, string>;
}

export async function saveReport(
  db: D1Database, device: Device, reportedAt: number, receivedAt: number, samples: ProviderSample[],
) {
  const id = device.id;
  const version = crypto.randomUUID();
  const payload = JSON.stringify(samples);
  const hourly = samples.flatMap(sample => {
    const fetchedAt = sample.fetchedAt;
    if (sample.failure || fetchedAt === null) return [];
    return sample.windows.flatMap(quota => {
      const cycle = weeklyCycle(quota);
      if (!cycle || fetchedAt < cycle.start || fetchedAt >= cycle.end || fetchedAt < receivedAt - 90 * minute) return [];
      return [{
        provider: sample.provider, kind: quota.kind, hour: Math.floor(fetchedAt / hour) * hour,
        sampledAt: fetchedAt, usedPercent: quota.usedPercent, resetsAt: cycle.end,
      }];
    });
  });

  const result = await db.batch([
    db.prepare(`
      UPDATE devices SET report_at = ?, last_seen_at = ?, report_version = ?
      WHERE id = ? AND token_hash = ? AND signed_out_at IS NULL AND (report_at IS NULL OR report_at < ?)
    `).bind(reportedAt, receivedAt, version, id, device.token_hash, reportedAt),
    db.prepare(`
      DELETE FROM snapshots
      WHERE device_id = ? AND EXISTS (SELECT 1 FROM devices WHERE id = ? AND report_version = ?)
      AND provider NOT IN (SELECT json_extract(value, '$.provider') FROM json_each(?))
    `).bind(id, id, version, payload),
    db.prepare(`
      INSERT INTO snapshots (device_id, provider, payload, attempted_at, auth_failures, auth_since)
      SELECT ?, json_extract(value, '$.provider'), value, json_extract(value, '$.attemptedAt'),
        CASE WHEN json_extract(value, '$.failure') = 'authentication' THEN 1 ELSE 0 END,
        CASE WHEN json_extract(value, '$.failure') = 'authentication' THEN json_extract(value, '$.attemptedAt') END
      FROM json_each(?) WHERE EXISTS (SELECT 1 FROM devices WHERE id = ? AND report_version = ?)
      ON CONFLICT (device_id, provider) DO UPDATE SET
        payload = excluded.payload, attempted_at = excluded.attempted_at,
        auth_failures = CASE WHEN excluded.auth_failures = 1 THEN snapshots.auth_failures + 1 ELSE 0 END,
        auth_since = CASE WHEN excluded.auth_failures = 1 THEN coalesce(snapshots.auth_since, excluded.auth_since) END
      WHERE excluded.attempted_at > snapshots.attempted_at
    `).bind(id, payload, id, version),
    db.prepare(`
      INSERT INTO usage_history (device_id, provider, kind, hour, sampled_at, used_percent, resets_at)
      SELECT ?, json_extract(value, '$.provider'), json_extract(value, '$.kind'), json_extract(value, '$.hour'),
        json_extract(value, '$.sampledAt'), json_extract(value, '$.usedPercent'), json_extract(value, '$.resetsAt')
      FROM json_each(?) WHERE EXISTS (SELECT 1 FROM devices WHERE id = ? AND report_version = ?)
      ON CONFLICT (device_id, provider, kind, hour) DO UPDATE SET sampled_at = excluded.sampled_at,
        used_percent = excluded.used_percent, resets_at = excluded.resets_at
      WHERE excluded.sampled_at > usage_history.sampled_at
    `).bind(id, JSON.stringify(hourly), id, version),
  ]);
  return result[0].meta.changes > 0;
}

export async function dashboard(db: D1Database, account: string, now: number) {
  const [config, devices, snapshots, alerts] = await db.batch([
    db.prepare("SELECT monitor_device_id, rules_json FROM accounts WHERE id = ?").bind(account),
    db.prepare(`
      SELECT id, name, role, created_at, last_seen_at, signed_out_at FROM devices
      WHERE account_id = ? ORDER BY created_at, id
    `).bind(account),
    db.prepare(`
      SELECT snapshots.device_id, snapshots.payload FROM snapshots JOIN devices ON devices.id = snapshots.device_id
      WHERE devices.account_id = ? ORDER BY snapshots.provider
    `).bind(account),
    db.prepare(`
      SELECT alerts.*, devices.name AS device_name FROM alerts JOIN devices ON devices.id = alerts.device_id
      WHERE alerts.account_id = ? AND alerts.created_at >= ? ORDER BY alerts.id DESC LIMIT 60
    `).bind(account, now - 14 * day),
  ]);

  const settings = config.results[0] as { monitor_device_id: string | null; rules_json: string };
  const ordered = devices.results as unknown as Omit<Device, "account_id" | "token_hash">[];
  const collectors = ordered.filter(device => device.role !== "viewer" && device.signed_out_at === null);
  const monitor = collectors.find(device => device.id === settings.monitor_device_id) ?? collectors[0];
  const samples = snapshots.results as { device_id: string; payload: string }[];
  return {
    account,
    monitorDeviceId: monitor?.id ?? null,
    rules: JSON.parse(settings.rules_json) as Rules,
    devices: ordered.map(device => ({
      id: device.id, name: device.name, role: device.role, createdAt: device.created_at,
      lastSeenAt: device.last_seen_at, signedOutAt: device.signed_out_at,
      providers: samples.filter(sample => sample.device_id === device.id).map(sample => JSON.parse(sample.payload) as ProviderSample),
    })),
    alerts: (alerts.results as unknown as StoredAlert[]).map(alert => ({
      id: alert.id, deviceId: alert.device_id, deviceName: alert.device_name,
      provider: alert.provider, kind: alert.kind, type: alert.type, cycle: alert.cycle,
      usedPercent: alert.used_percent, createdAt: alert.created_at,
    })),
  };
}
