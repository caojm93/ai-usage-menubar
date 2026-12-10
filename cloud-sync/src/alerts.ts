import webpush from "web-push";
import { legacyAccounts, type Env, type StoredAlert } from "./db.ts";
import { day, minute, providerNames, quietNow, weeklyAlert, type ProviderSample, type Rules } from "./model.ts";

interface MonitorSample {
  account_id: string;
  rules_json: string;
  device_id: string;
  last_online: number;
  provider: string | null;
  payload: string | null;
  auth_failures: number | null;
  auth_since: number | null;
}

interface Candidate {
  account: string;
  device: string;
  provider: string;
  kind: string;
  type: string;
  cycle: number;
  used: number | null;
  attemptedAt?: number;
}


export async function evaluate(env: Env, now: number, account?: string) {
  const legacy = JSON.stringify(Object.keys(legacyAccounts(env)));
  const { results } = await env.DB.prepare(`
    SELECT accounts.id AS account_id, accounts.rules_json, devices.id AS device_id,
      max(coalesce(devices.last_seen_at, devices.created_at), coalesce(devices.authorized_at, devices.created_at)) AS last_online,
      snapshots.provider, snapshots.payload, snapshots.auth_failures, snapshots.auth_since
    FROM accounts JOIN devices ON devices.id = (
      SELECT d.id FROM devices d WHERE d.account_id = accounts.id AND d.role != 'viewer' AND d.signed_out_at IS NULL
      ORDER BY (d.id IS accounts.monitor_device_id) DESC, d.created_at, d.id LIMIT 1
    )
    LEFT JOIN snapshots ON snapshots.device_id = devices.id
    WHERE (? IS NULL OR accounts.id = ?)
      AND (EXISTS (SELECT 1 FROM account_credentials WHERE account_id = accounts.id)
        OR accounts.id IN (SELECT value FROM json_each(?)))
  `).bind(account ?? null, account ?? null, legacy).all<MonitorSample>();

  const candidates: Candidate[] = [];
  const offline = new Set<string>();
  for (const row of results) {
    const rule = JSON.parse(row.rules_json) as Rules;
    const source = { account: row.account_id, device: row.device_id };
    if (row.last_online < now - 45 * minute) {
      if (rule.healthEnabled && !offline.has(row.device_id)) {
        offline.add(row.device_id);
        candidates.push({ ...source, provider: "", kind: "", type: "offline", cycle: row.last_online, used: null });
      }
      continue;
    }
    if (!row.payload) continue;
    const sample: ProviderSample = JSON.parse(row.payload);
    if (sample.failure === "authentication" && rule.healthEnabled &&
        (row.auth_failures ?? 0) >= 2 && row.auth_since !== null) {
      candidates.push({
        ...source, provider: sample.provider, kind: "", type: "authentication", cycle: row.auth_since, used: null,
        attemptedAt: sample.attemptedAt,
      });
    }
    if (sample.failure || sample.fetchedAt === null) continue;
    for (const quota of sample.windows) {
      const alert = weeklyAlert(quota, sample.fetchedAt, now, rule);
      if (alert) candidates.push({
        ...source, provider: sample.provider, kind: quota.kind, ...alert, used: quota.usedPercent, attemptedAt: sample.attemptedAt,
      });
    }
  }

  if (candidates.length === 0) return false;
  const result = await env.DB.prepare(`
    WITH incoming AS (
      SELECT json_extract(value, '$.account') AS account, json_extract(value, '$.device') AS device,
        json_extract(value, '$.provider') AS provider, json_extract(value, '$.kind') AS kind,
        json_extract(value, '$.type') AS type, json_extract(value, '$.cycle') AS cycle,
        json_extract(value, '$.used') AS used, json_extract(value, '$.attemptedAt') AS attempted_at
      FROM json_each(?)
    )
    INSERT OR IGNORE INTO alerts (account_id, device_id, provider, kind, type, cycle, used_percent, created_at)
    SELECT account, device, provider, kind, type, cycle, used, ? FROM incoming
    WHERE device = (
      SELECT d.id FROM devices d JOIN accounts a ON a.id = d.account_id
      WHERE d.account_id = incoming.account AND d.role != 'viewer' AND d.signed_out_at IS NULL
      ORDER BY (d.id IS a.monitor_device_id) DESC, d.created_at, d.id LIMIT 1
    )
      AND (CASE WHEN type = 'offline' THEN EXISTS (
        SELECT 1 FROM devices WHERE id = incoming.device
          AND max(coalesce(last_seen_at, created_at), coalesce(authorized_at, created_at)) = incoming.cycle
      ) ELSE EXISTS (
        SELECT 1 FROM snapshots WHERE device_id = incoming.device AND provider = incoming.provider
          AND attempted_at = incoming.attempted_at
      ) END)
      AND NOT EXISTS (
        SELECT 1 FROM alerts WHERE device_id = incoming.device
          AND provider = incoming.provider AND kind = incoming.kind
          AND type IN (incoming.type, CASE WHEN incoming.type = 'high' THEN 'critical' ELSE incoming.type END)
          AND cycle BETWEEN incoming.cycle - CASE WHEN incoming.used IS NULL THEN 0 ELSE 2 * 60000 END
                        AND incoming.cycle + CASE WHEN incoming.used IS NULL THEN 0 ELSE 2 * 60000 END
      )
  `).bind(JSON.stringify(candidates), now).run();
  return result.meta.changes > 0;
}

interface PushTarget {
  endpoint: string;
  p256dh: string;
  auth: string;
}

export function pushReady(env: Env): boolean {
  return Boolean(env.VAPID_PUBLIC_KEY && env.VAPID_PRIVATE_KEY && env.VAPID_SUBJECT);
}

export function alertMessage(alert: StoredAlert) {
  const name = providerNames[alert.provider] ?? "AI Usage";
  const used = alert.used_percent === null ? "" : `${Math.round(alert.used_percent)}%`;
  switch (alert.type) {
    case "high":
    case "critical":
      return { title: "周额度用量偏高", body: `${alert.device_name} · ${name} 已用 ${used}` };
    case "low48":
    case "low24":
      return { title: "周额度用量偏低", body: `${alert.device_name} · ${name} 已用 ${used}，本周期即将重置` };
    case "authentication":
      return { title: "Agent 需要重新登录", body: `${alert.device_name} · ${name}` };
    default:
      return { title: "采集设备离线", body: `${alert.device_name} 已超过 45 分钟未上报` };
  }
}

export async function push(
  env: Env, target: PushTarget, payload: { title: string; body: string; tag: string }, urgent = false,
) {
  const request = webpush.generateRequestDetails(
    { endpoint: target.endpoint, keys: { p256dh: target.p256dh, auth: target.auth } },
    JSON.stringify(payload),
    {
      TTL: 900,
      urgency: urgent ? "high" : "normal",
      vapidDetails: {
        subject: env.VAPID_SUBJECT!, publicKey: env.VAPID_PUBLIC_KEY!, privateKey: env.VAPID_PRIVATE_KEY!,
      },
    },
  );
  const headers = new Headers();
  for (const [name, value] of Object.entries(request.headers)) headers.set(name, String(value));
  headers.delete("Content-Length");
  const response = await fetch(request.endpoint, {
    method: "POST", headers, body: request.body ? Uint8Array.from(request.body) : null,
    redirect: "manual", signal: AbortSignal.timeout(8000),
  });
  await response.body?.cancel();
  return response.status;
}

export async function deliver(env: Env, now: number) {
  if (!pushReady(env)) return;
  const legacy = JSON.stringify(Object.keys(legacyAccounts(env)));
  await env.DB.prepare(`
    INSERT OR IGNORE INTO deliveries (alert_id, subscription_id, next_at)
    SELECT alerts.id, subscriptions.id, ? FROM alerts
    JOIN sessions ON sessions.account_id = alerts.account_id
    JOIN devices ON devices.id = alerts.device_id AND devices.signed_out_at IS NULL
    JOIN subscriptions ON subscriptions.session_id = sessions.id
    WHERE alerts.created_at >= ? AND alerts.created_at >= subscriptions.created_at
      AND sessions.expires_at > ? AND (EXISTS (SELECT 1 FROM account_credentials WHERE account_id = alerts.account_id)
          OR alerts.account_id IN (SELECT value FROM json_each(?)))
  `).bind(now, now - day, now, legacy).run();

  const { results } = await env.DB.prepare(`
    UPDATE deliveries SET attempts = attempts + 1, next_at = ?
    WHERE (alert_id, subscription_id) IN (
      SELECT deliveries.alert_id, deliveries.subscription_id FROM deliveries
      JOIN alerts ON alerts.id = deliveries.alert_id
      JOIN devices ON devices.id = alerts.device_id AND devices.signed_out_at IS NULL
      JOIN subscriptions ON subscriptions.id = deliveries.subscription_id
      JOIN sessions ON sessions.id = subscriptions.session_id
      WHERE done = 0 AND next_at <= ? AND attempts < 6 AND sessions.expires_at > ?
        AND (alerts.type IN ('offline', 'authentication') OR alerts.cycle > ?)
        AND alerts.created_at >= ? AND (EXISTS (SELECT 1 FROM account_credentials WHERE account_id = alerts.account_id)
          OR alerts.account_id IN (SELECT value FROM json_each(?)))
      ORDER BY next_at LIMIT 10
    )
    RETURNING alert_id, subscription_id, attempts
  `).bind(now + 5 * minute, now, now, now, now - day, legacy)
    .all<{ alert_id: number; subscription_id: number; attempts: number }>();

  if (!results.length) return;
  const rows = await env.DB.batch(results.map(row => env.DB.prepare(`
    SELECT alerts.*, devices.name AS device_name, accounts.rules_json,
      subscriptions.endpoint, subscriptions.p256dh, subscriptions.auth
    FROM alerts JOIN devices ON devices.id = alerts.device_id
    JOIN accounts ON accounts.id = alerts.account_id
    JOIN subscriptions ON subscriptions.id = ?
    WHERE alerts.id = ? AND devices.signed_out_at IS NULL
  `).bind(row.subscription_id, row.alert_id)));

  await Promise.all(rows.map(async (result, index) => {
    const alert = result.results[0] as unknown as (StoredAlert & PushTarget & { rules_json: string }) | undefined;
    if (!alert) return;
    const row = results[index];
    if ((alert.type === "low24" || alert.type === "low48") && quietNow(now, JSON.parse(alert.rules_json))) {
      await env.DB.prepare(`
        UPDATE deliveries SET attempts = attempts - 1, next_at = ?
        WHERE alert_id = ? AND subscription_id = ? AND attempts = ?
      `).bind(now + 15 * minute, row.alert_id, row.subscription_id, row.attempts).run();
      return;
    }
    let status = 503;
    try {
      status = await push(env, alert, { ...alertMessage(alert), tag: `alert-${alert.id}` }, alert.type === "critical");
    } catch {
      // The lease expires automatically if the network request or worker stops midway.
    }
    if (status === 404 || status === 410) {
      await env.DB.prepare("DELETE FROM subscriptions WHERE id = ?").bind(row.subscription_id).run();
    } else {
      const retryable = status === 429 || status >= 500;
      await env.DB.prepare(`
        UPDATE deliveries SET done = ?, next_at = ?
        WHERE alert_id = ? AND subscription_id = ? AND attempts = ?
      `).bind(retryable ? 0 : 1, now + 2 ** row.attempts * 5 * minute,
        row.alert_id, row.subscription_id, row.attempts).run();
    }
  }));
}

export async function scheduled(env: Env, now: number) {
  await env.DB.batch([
    env.DB.prepare("DELETE FROM pairings WHERE expires_at <= ?").bind(now),
    env.DB.prepare("DELETE FROM sessions WHERE expires_at <= ?").bind(now),
    env.DB.prepare("DELETE FROM usage_history WHERE hour < ?").bind(now - 30 * day),
    env.DB.prepare("DELETE FROM alerts WHERE created_at < ?").bind(now - 30 * day),
  ]);
  await evaluate(env, now);
  await deliver(env, now);
}
