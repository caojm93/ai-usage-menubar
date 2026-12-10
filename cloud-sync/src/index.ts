import { accountSalt, authenticate, authorizeDevice, deviceDetails, installationFrom } from "./auth.ts";
import { deliver, evaluate, push, pushReady, scheduled } from "./alerts.ts";
import { dashboard, legacyAccounts, saveReport, type Device, type Env } from "./db.ts";
import { day, defaultRules, minute, rulesFrom, snapshotFrom } from "./model.ts";
import { APIError, bearer, body, cookie, hash, random, sameOrigin, sessionToken, subscriptionFrom } from "./security.ts";

const privateHeaders = { "Cache-Control": "private, no-store", "X-Content-Type-Options": "nosniff" };
const pairingPattern = /^[a-f0-9]{16}$/;
const idPattern = /^[a-f0-9]{32}$/;

function json(value: unknown, status = 200, extra?: HeadersInit) {
  const headers = new Headers(extra);
  for (const [name, value] of Object.entries(privateHeaders)) headers.set(name, value);
  return Response.json(value, { status, headers });
}

async function rateLimit(request: Request, env: Env, action: string) {
  const address = request.headers.get("CF-Connecting-IP") ?? "local";
  if (!(await env.AUTH_LIMIT.limit({ key: `${action}:${address}` })).success) {
    throw new APIError(429, "try_later");
  }
}

async function browserSession(request: Request, env: Env, now: number) {
  const token = sessionToken(request);
  const session = token && await env.DB.prepare(`
    SELECT sessions.id, sessions.account_id, account_credentials.account_id AS registered FROM sessions
    LEFT JOIN account_credentials ON account_credentials.account_id = sessions.account_id
    WHERE sessions.id = ? AND sessions.expires_at > ?
  `).bind(await hash(token), now).first<{ id: string; account_id: string; registered: string | null }>();
  if (!session || (!session.registered && !Object.hasOwn(legacyAccounts(env), session.account_id))) {
    throw new APIError(401, "sign_in_required");
  }
  return session;
}

async function signedDevice(request: Request, env: Env) {
  const token = bearer(request);
  const device = token && await env.DB.prepare(`
    SELECT devices.*, account_credentials.account_id AS registered FROM devices
    LEFT JOIN account_credentials ON account_credentials.account_id = devices.account_id
    WHERE devices.token_hash = ? AND devices.signed_out_at IS NULL
  `).bind(await hash(`device:${token}`)).first<Device & { registered: string | null }>();
  if (!device || (!device.registered && !Object.hasOwn(legacyAccounts(env), device.account_id))) {
    throw new APIError(401, "device_revoked");
  }
  return device;
}

async function api(request: Request, env: Env, ctx: ExecutionContext, url: URL) {
  const { pathname: path } = url;
  const method = request.method;
  const now = Date.now();

  if (path === "/v1/config" && method === "GET") {
    return json({ vapidPublicKey: pushReady(env) ? env.VAPID_PUBLIC_KEY : null });
  }
  if (path === "/v1/account/salt" && method === "POST") {
    await rateLimit(request, env, "account-salt");
    return json(await accountSalt(await body(request), env));
  }
  if ((path === "/v1/device/register" || path === "/v1/device/login") && method === "POST") {
    const registering = path.endsWith("/register");
    await rateLimit(request, env, registering ? "register" : "device-login");
    return json(await authorizeDevice(await body(request), env, now, registering), registering ? 201 : 200);
  }
  if (path === "/v1/login" && method === "POST") {
    sameOrigin(request);
    await rateLimit(request, env, "login");
    const account = await authenticate(await body(request), env);
    const token = random(32);
    const sessionId = await hash(token);
    const previous = sessionToken(request);
    await env.DB.batch([
      env.DB.prepare("INSERT OR IGNORE INTO accounts (id, rules_json) VALUES (?, ?)")
        .bind(account, JSON.stringify(defaultRules)),
      env.DB.prepare("DELETE FROM sessions WHERE id = ?").bind(previous ? await hash(previous) : ""),
      env.DB.prepare("INSERT INTO sessions (id, account_id, created_at, expires_at) VALUES (?, ?, ?, ?)")
        .bind(sessionId, account, now, now + 30 * day),
    ]);
    return json({ account }, 200, { "Set-Cookie": cookie(token, 30 * day / 1000) });
  }
  if (path === "/v1/logout" && method === "POST") {
    sameOrigin(request);
    const token = sessionToken(request);
    if (token) await env.DB.prepare("DELETE FROM sessions WHERE id = ?").bind(await hash(token)).run();
    return json({ signedOut: true }, 200, { "Set-Cookie": cookie("", 0) });
  }

  if (path === "/v1/pairings" && method === "POST") {
    await rateLimit(request, env, "pairing");
    const { name, role } = deviceDetails(await body(request));
    const code = random(8);
    const proof = random(32);
    const expiresAt = now + 10 * minute;
    await env.DB.prepare(`
      INSERT INTO pairings (code, proof_hash, device_id, name, role, expires_at) VALUES (?, ?, ?, ?, ?, ?)
    `).bind(code, await hash(proof), random(16), name, role, expiresAt).run();
    return json({ code, proof, expiresAt }, 201);
  }

  const pairing = /^\/v1\/pairings\/([a-f0-9]{16})(\/claim)?$/.exec(path);
  if (pairing?.[2] && method === "POST") {
    const proof = bearer(request);
    if (!proof) throw new APIError(401, "invalid_pairing");
    const proofHash = await hash(proof);
    const pairingRow = await env.DB.prepare(`
      SELECT device_id, account_id, claimed_at FROM pairings WHERE code = ? AND proof_hash = ? AND expires_at > ?
    `).bind(pairing[1], proofHash, now).first<{ device_id: string; account_id: string | null; claimed_at: number | null }>();
    if (!pairingRow) throw new APIError(410, "pairing_expired");
    const account = pairingRow.account_id;
    if (!account) return json({ pending: true }, 202);
    if (!Object.hasOwn(legacyAccounts(env), account) && !await env.DB.prepare(
      "SELECT account_id FROM account_credentials WHERE account_id = ?"
    ).bind(account).first()) throw new APIError(410, "pairing_expired");
    if (pairingRow.claimed_at === null) {
      await env.DB.batch([
        env.DB.prepare(`
          INSERT OR IGNORE INTO devices (id, account_id, token_hash, name, role, created_at)
          SELECT device_id, account_id, ?, name, role, ? FROM pairings
          WHERE code = ? AND proof_hash = ? AND account_id IS NOT NULL AND claimed_at IS NULL AND expires_at > ?
        `).bind(await hash(`device:${proof}`), now, pairing[1], proofHash, now),
        env.DB.prepare(`
          UPDATE pairings SET claimed_at = ? WHERE code = ? AND proof_hash = ?
            AND claimed_at IS NULL AND EXISTS (SELECT 1 FROM devices WHERE id = pairings.device_id)
        `).bind(now, pairing[1], proofHash),
      ]);
    }
    const device = await env.DB.prepare("SELECT id, name, role FROM devices WHERE id = ?")
      .bind(pairingRow.device_id).first();
    if (!device) throw new APIError(410, "pairing_expired");
    return json({ device, account });
  }

  if (path === "/v1/device" && method === "DELETE") {
    const device = await signedDevice(request, env);
    await env.DB.prepare("DELETE FROM devices WHERE id = ? AND token_hash = ?").bind(device.id, device.token_hash).run();
    return json({ revoked: true });
  }
  if (path === "/v1/device/sign-out" && method === "POST") {
    const device = await signedDevice(request, env);
    const installation = request.body ? installationFrom(await body(request)) : null;
    await env.DB.prepare(`
      UPDATE devices SET signed_out_at = ?, installation_id = coalesce(installation_id, (
        SELECT ? WHERE NOT EXISTS (
          SELECT 1 FROM devices AS other WHERE other.account_id = devices.account_id AND other.installation_id = ?
        )
      ))
      WHERE id = ? AND token_hash = ?
    `).bind(now, installation, installation, device.id, device.token_hash).run();
    return json({ signedOut: true });
  }
  if (path === "/v1/snapshots" && method === "POST") {
    const device = await signedDevice(request, env);
    if (device.role === "viewer") throw new APIError(403, "collector_required");
    const report = snapshotFrom(await body(request), now);
    if (!report) throw new APIError(400, "invalid_snapshot");
    if (await saveReport(env.DB, device, report.reportedAt, now, report.samples)) {
      ctx.waitUntil((async () => {
        const added = await evaluate(env, now, device.account_id);
        // Cron also retries pending deliveries if the Worker is interrupted.
        if (added) await deliver(env, now);
      })());
    }
    return json({ accepted: true });
  }

  if (path === "/v1/dashboard" && method === "GET") {
    let account: string;
    if (request.headers.has("Authorization")) {
      const device = await signedDevice(request, env);
      account = device.account_id;
    } else {
      account = (await browserSession(request, env, now)).account_id;
    }
    const value = JSON.stringify(await dashboard(env.DB, account, now));
    const etag = `"${await hash(value)}"`;
    const headers = { ...privateHeaders, ETag: etag, "Content-Type": "application/json; charset=utf-8" };
    const cachedTags = request.headers.get("If-None-Match")?.split(",") ?? [];
    if (cachedTags.some(tag => tag.trim().replace(/^W\//, "") === etag)) {
      return new Response(null, { status: 304, headers });
    }
    return new Response(value, { headers });
  }

  if (method !== "GET") sameOrigin(request);
  const session = await browserSession(request, env, now);
  const account = session.account_id;

  if (path === "/v1/pairing-lookup" && method === "POST" && !pairing) {
    const input = await body(request);
    const code = typeof input.code === "string" ? input.code.replace(/[-\s]/g, "").toLowerCase() : "";
    if (!pairingPattern.test(code)) throw new APIError(400, "invalid_pairing");
    const pending = await env.DB.prepare(`
      SELECT name, role, expires_at AS expiresAt FROM pairings
      WHERE code = ? AND expires_at > ? AND account_id IS NULL
    `).bind(code, now).first();
    if (!pending) throw new APIError(410, "pairing_expired");
    return json({ code, ...pending });
  }
  if (pairing && !pairing[2] && method === "POST") {
    const result = await env.DB.prepare(`
      UPDATE pairings SET account_id = ? WHERE code = ? AND account_id IS NULL AND expires_at > ?
    `).bind(account, pairing[1], now).run();
    if (!result.meta.changes) throw new APIError(410, "pairing_expired");
    return json({ approved: true });
  }
  if (path === "/v1/settings" && method === "PUT") {
    const input = await body(request);
    const rule = rulesFrom(input.rules);
    const source = input.monitorDeviceId;
    if (!rule || (source !== null && (typeof source !== "string" || !idPattern.test(source)))) {
      throw new APIError(400, "invalid_settings");
    }
    const result = await env.DB.prepare(`
      UPDATE accounts SET monitor_device_id = ?, rules_json = ? WHERE id = ?
        AND (? IS NULL OR EXISTS (SELECT 1 FROM devices WHERE account_id = ? AND id = ? AND role != 'viewer' AND signed_out_at IS NULL))
    `).bind(source, JSON.stringify(rule), account, source, account, source).run();
    if (!result.meta.changes) throw new APIError(404, "unknown_device");
    ctx.waitUntil(evaluate(env, now, account));
    return json({ saved: true });
  }
  const devicePath = /^\/v1\/devices\/([a-f0-9]{32})$/.exec(path);
  if (devicePath && method === "DELETE") {
    const result = await env.DB.prepare("DELETE FROM devices WHERE id = ? AND account_id = ?")
      .bind(devicePath[1], account).run();
    if (!result.meta.changes) throw new APIError(404, "unknown_device");
    return json({ revoked: true });
  }
  if (path === "/v1/history" && method === "GET") {
    const id = url.searchParams.get("deviceId");
    const provider = url.searchParams.get("provider") ?? "";
    const kind = url.searchParams.get("kind") ?? "";
    if (!id || !idPattern.test(id) || provider.length > 40 || kind.length > 40) throw new APIError(400, "invalid_history");
    const { results } = await env.DB.prepare(`
      SELECT usage_history.hour AS at, used_percent AS usedPercent, resets_at AS resetsAt
      FROM usage_history JOIN devices ON devices.id = usage_history.device_id
      WHERE devices.id = ? AND devices.account_id = ? AND provider = ? AND kind = ?
        AND hour >= ?
      ORDER BY hour
    `).bind(id, account, provider, kind, now - 7 * day).all();
    return json({ points: results });
  }

  if (path === "/v1/subscriptions" && method === "POST") {
    if (!pushReady(env)) throw new APIError(503, "push_unavailable");
    const target = subscriptionFrom(await body(request));
    if (!target) throw new APIError(400, "invalid_subscription");
    const result = await env.DB.prepare(`
      INSERT INTO subscriptions (session_id, endpoint, p256dh, auth, created_at) VALUES (?, ?, ?, ?, ?)
      ON CONFLICT(endpoint) DO UPDATE SET session_id = excluded.session_id, p256dh = excluded.p256dh,
        auth = excluded.auth, created_at = CASE WHEN subscriptions.session_id = excluded.session_id
          THEN subscriptions.created_at ELSE excluded.created_at END
      WHERE subscriptions.session_id IN (SELECT id FROM sessions WHERE account_id = ?)
    `).bind(session.id, target.endpoint, target.keys.p256dh, target.keys.auth, now, account).run();
    if (!result.meta.changes) throw new APIError(409, "subscription_conflict");
    return json({ subscribed: true });
  }
  if (path === "/v1/subscriptions" && method === "DELETE") {
    const input = await body(request);
    if (typeof input.endpoint !== "string" || input.endpoint.length > 2048) throw new APIError(400, "invalid_subscription");
    await env.DB.prepare("DELETE FROM subscriptions WHERE endpoint = ? AND session_id = ?")
      .bind(input.endpoint, session.id).run();
    return json({ subscribed: false });
  }
  if (path === "/v1/subscriptions/test" && method === "POST") {
    await rateLimit(request, env, "push-test");
    const input = await body(request);
    if (typeof input.endpoint !== "string" || input.endpoint.length > 2048) throw new APIError(400, "invalid_subscription");
    const target = await env.DB.prepare("SELECT endpoint, p256dh, auth FROM subscriptions WHERE endpoint = ? AND session_id = ?")
      .bind(input.endpoint, session.id).first<{ endpoint: string; p256dh: string; auth: string }>();
    if (!target || !pushReady(env)) throw new APIError(400, "push_unavailable");
    let status = 503;
    try {
      status = await push(env, target, { title: "AI Usage", body: "这台设备已收到测试提醒。", tag: "push-test" });
    } catch {
      throw new APIError(502, "push_failed");
    }
    if (status === 404 || status === 410) {
      await env.DB.prepare("DELETE FROM subscriptions WHERE endpoint = ? AND session_id = ?")
        .bind(target.endpoint, session.id).run();
    }
    if (status < 200 || status >= 300) throw new APIError(502, "push_failed");
    return json({ sent: true });
  }

  throw new APIError(404, "unknown_route");
}

export default {
  async fetch(request, env, ctx) {
    const url = new URL(request.url);
    if (url.protocol === "http:" && !["localhost", "127.0.0.1", "[::1]"].includes(url.hostname)) {
      url.protocol = "https:";
      return Response.redirect(url.toString(), 308);
    }
    if (!url.pathname.startsWith("/v1/")) {
      const asset = await env.ASSETS.fetch(request);
      const response = new Response(asset.body, asset);
      response.headers.set("Content-Security-Policy", "default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' data:; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'self'");
      response.headers.set("Referrer-Policy", "no-referrer");
      response.headers.set("X-Content-Type-Options", "nosniff");
      return response;
    }
    try {
      return await api(request, env, ctx, url);
    } catch (error) {
      if (error instanceof APIError) return json({ error: error.code }, error.status);
      console.error("Cloud sync request failed", request.method, url.pathname.split("/")[2]);
      return json({ error: "service_unavailable" }, 500);
    }
  },
  async scheduled(_controller, env) {
    await scheduled(env, Date.now());
  },
} satisfies ExportedHandler<Env>;
