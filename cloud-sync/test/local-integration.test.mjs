import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { readFileSync } from "node:fs";
import test from "node:test";

const origin = process.env.SYNC_TEST_ORIGIN || "http://127.0.0.1:8787";
const keyFile = process.env.SYNC_TEST_KEYS;
const hour = 3_600_000;

test("local Workers and D1 complete pairing, report, notifications and revocation", { skip: !keyFile }, async () => {
  const keys = JSON.parse(readFileSync(keyFile, "utf8"));
  const [mainUser, otherUser] = Object.keys(keys);
  async function api(path, { method = "GET", payload, token, cookie, expected = 200, headers = {} } = {}) {
    const response = await fetch(origin + "/v1" + path, {
      method,
      headers: {
        Origin: origin,
        ...(payload ? { "Content-Type": "application/json" } : {}),
        ...(token ? { Authorization: `Bearer ${token}` } : {}),
        ...(cookie ? { Cookie: cookie } : {}),
        ...headers,
      },
      body: payload ? JSON.stringify(payload) : undefined,
    });
    assert.equal(response.status, expected, `${method} ${path} expected ${expected}`);
    const value = response.status === 304 ? null : await response.json();
    return { value, headers: response.headers };
  }

  async function login(email) {
    const { headers } = await api("/login", { method: "POST", payload: { email, key: keys[email] } });
    const cookie = headers.get("set-cookie");
    assert.match(cookie, /Secure; HttpOnly; SameSite=Strict/);
    return cookie.split(";")[0];
  }

  async function pair(name, role, cookie) {
    const { value: request } = await api("/pairings", { method: "POST", payload: { name, role }, expected: 201 });
    const path = "/pairings/" + request.code;
    await api(path + "/claim", { method: "POST", token: request.proof, expected: 202 });
    const pending = await api("/pairing-lookup", { method: "POST", cookie, payload: { code: request.code } });
    assert.equal(pending.value.name, name);
    await api(path, { method: "POST", cookie });
    const { value: { device } } = await api(path + "/claim", { method: "POST", token: request.proof });
    assert.equal((await api(path + "/claim", { method: "POST", token: request.proof })).value.device.id, device.id);
    return { ...device, token: request.proof };
  }

  const cookie = await login(mainUser);
  const other = await login(otherUser);
  await api("/dashboard", { expected: 401 });
  await api("/logout", { method: "POST", cookie, headers: { Origin: "https://other.example.test" }, expected: 403 });
  const mac = await pair("Test Mac mini", "collector", cookie);
  const viewer = await pair("Test MacBook", "viewer", cookie);
  const secondary = await pair("Secondary Mac", "hybrid", cookie);
  const now = Date.now();
  const dashboard = (await api("/dashboard", { cookie })).value;
  assert.equal(dashboard.monitorDeviceId, mac.id);
  const settings = { rules: { ...dashboard.rules, quietHours: false }, monitorDeviceId: mac.id };
  await api("/settings", { method: "PUT", cookie, payload: settings });
  await api("/settings", { method: "PUT", cookie: other, expected: 404, payload: settings });

  const reading = (provider, usedPercent, hoursLeft) => ({
    provider, attemptedAt: now, fetchedAt: now - 100,
    windows: [{ kind: "weekly", usedPercent, resetsAt: now + hoursLeft * hour }],
    accessToken: "must-never-be-retained",
  });
  const sample = { reportedAt: now, providers: [reading("codex", 88, 96), reading("claude", 12, 36)] };
  const upload = (device, payload, expected = 200) =>
    api("/snapshots", { method: "POST", token: device.token, payload, expected });
  await upload(viewer, sample, 403);
  await upload(mac, sample);
  await upload(secondary, sample);
  for (const offset of [0, -1]) await upload(mac, { reportedAt: now + offset, providers: [] });

  const history = `/history?deviceId=${mac.id}&provider=codex&kind=weekly`;
  assert.equal((await api(history, { cookie })).value.points[0].usedPercent, 88);
  assert.deepEqual((await api(history, { cookie: other })).value.points, []);
  assert.equal((await api("/dashboard", { cookie: other })).value.devices.length, 0);

  for (const offset of [1, 2]) {
    const failed = { provider: "gemini", attemptedAt: now + offset, failure: "authentication", windows: [] };
    await upload(mac, { reportedAt: now + offset, providers: [...sample.providers, failed] });
  }

  assert.equal((await fetch(origin + "/cdn-cgi/local/scheduled")).status, 200);
  const { value: read, headers } = await api("/dashboard", { token: viewer.token });
  assert.deepEqual(read.alerts.map(alert => alert.type).sort(), ["authentication", "high", "low48"]);
  assert.ok(read.alerts.every(alert => alert.deviceId === mac.id));
  assert.equal(read.devices.find(device => device.id === mac.id).providers.length, 3);
  assert.doesNotMatch(JSON.stringify(read), /must-never-be-retained/);
  await api("/dashboard", { token: viewer.token, expected: 304, headers: { "If-None-Match": headers.get("etag") } });
  await api("/dashboard", { token: viewer.token, expected: 304, headers: { "If-None-Match": `W/${headers.get("etag")}` } });

  const installationId = randomUUID();
  await api("/device/sign-out", { method: "POST", token: mac.token, payload: { installationId } });
  await api("/dashboard", { token: mac.token, expected: 401 });
  const { value: resumed } = await api("/device/login", {
    method: "POST",
    payload: { email: mainUser, key: keys[mainUser], name: mac.name, role: mac.role, installationId },
  });
  assert.equal(resumed.device.id, mac.id);
  assert.equal((await api(history, { cookie })).value.points[0].usedPercent, 88);

  await api(`/devices/${mac.id}`, { method: "DELETE", cookie: other, expected: 404 });
  for (const device of [mac, secondary]) await api(`/devices/${device.id}`, { method: "DELETE", cookie });
  await api("/dashboard", { token: mac.token, expected: 401 });
  await api("/device", { method: "DELETE", token: viewer.token });
  await api("/logout", { method: "POST", cookie });
  await api("/dashboard", { cookie, expected: 401 });
});
