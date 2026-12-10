import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { createECDH, pbkdf2Sync, randomBytes, randomUUID } from "node:crypto";
import { mkdtempSync, readFileSync, readdirSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";
import ece from "http_ece";
import { Miniflare, convertV4MiniflareOptions } from "miniflare";
import webpush from "web-push";

test("workerd signs and encrypts Web Push for the subscribed browser", async t => {
  const build = mkdtempSync(join(tmpdir(), "ai-usage-push-test-"));
  t.after(() => rmSync(build, { recursive: true, force: true }));
  const project = fileURLToPath(new URL("../", import.meta.url));
  execFileSync(process.execPath, ["node_modules/wrangler/bin/wrangler.js", "deploy", "--dry-run", "--outdir", build], {
    cwd: project,
    env: { ...process.env, WRANGLER_SEND_METRICS: "false" },
  });

  const account = "push-test";
  const salt = randomBytes(16);
  const verifier = pbkdf2Sync("push-test account password", salt, 600_000, 32, "sha256").toString("hex");
  const { publicKey, privateKey } = webpush.generateVAPIDKeys();
  const browser = createECDH("prime256v1");
  browser.generateKeys();
  const secret = randomBytes(16);
  const messages = [];
  const endpoint = "https://fcm.googleapis.com/fcm/send/test-subscription";
  const runtime = new Miniflare(convertV4MiniflareOptions({ workers: [{
    name: "sync",
    compatibilityDate: "2025-12-01",
    compatibilityFlags: ["nodejs_compat"],
    modules: [{ type: "ESModule", path: "index.js", contents: readFileSync(join(build, "index.js"), "utf8") }],
    d1Databases: { DB: "db" },
    ratelimits: { AUTH_LIMIT: { namespace_id: "1001", simple: { limit: 20, period: 60 } } },
    bindings: {
      VAPID_PUBLIC_KEY: publicKey,
      VAPID_PRIVATE_KEY: privateKey,
      VAPID_SUBJECT: "mailto:push-test@example.test",
    },
    outboundService: async request => {
      assert.equal(request.url, endpoint);
      assert.match(request.headers.get("Authorization"), /vapid t=.+k=/);
      assert.equal(request.headers.get("Content-Encoding"), "aes128gcm");
      const encrypted = Buffer.from(await request.arrayBuffer());
      const decrypted = ece.decrypt(encrypted, { version: "aes128gcm", privateKey: browser, authSecret: secret });
      messages.push(JSON.parse(decrypted.toString()));
      return new Response(null, { status: 201 });
    },
  }] }));
  try {
    const db = await runtime.getD1Database("DB");
    const migrations = join(project, "migrations");
    for (const file of readdirSync(migrations).sort()) {
      await db.exec(readFileSync(join(migrations, file), "utf8")
        .split(";").map(line => line.trim().replace(/\n/g, " ")).filter(Boolean).join("\n"));
    }
    const origin = "https://ai-usage.example.test";
    let cookie;
    async function post(path, payload, status = 200, token) {
      const response = await runtime.dispatchFetch(origin + "/v1" + path, {
        method: "POST",
        headers: {
          Origin: origin,
          "Content-Type": "application/json",
          ...(cookie ? { Cookie: cookie } : {}),
          ...(token ? { Authorization: `Bearer ${token}` } : {}),
        },
        body: JSON.stringify(payload),
      });
      const value = await response.json();
      assert.equal(response.status, status, JSON.stringify(value));
      return { value, headers: response.headers };
    }

    const { value: device } = await post("/device/register", {
      account, verifier, salt: salt.toString("hex"), name: "Mock Push Mac",
      role: "collector", installationId: randomUUID(),
    }, 201);
    cookie = (await post("/login", { account, verifier })).headers.get("Set-Cookie").split(";")[0];
    await post("/subscriptions", {
      endpoint, keys: { p256dh: browser.getPublicKey().toString("base64url"), auth: secret.toString("base64url") },
    });
    await post("/subscriptions/test", { endpoint });
    const now = Date.now();
    await post("/snapshots", { reportedAt: now, providers: [{
      provider: "codex", attemptedAt: now, fetchedAt: now,
      windows: [{ kind: "weekly", usedPercent: 98, resetsAt: now + 86_400_000 }],
    }] }, 200, device.token);
    for (let retry = 0; retry < 25 && messages.length < 2; retry++) {
      await new Promise(resolve => setTimeout(resolve, 100));
    }
    assert.equal(messages[0]?.tag, "push-test");
    assert.match(messages[1]?.tag, /^alert-/);
    assert.match(messages[1]?.body, /98%/);
  } finally {
    await runtime.dispose();
  }
});
