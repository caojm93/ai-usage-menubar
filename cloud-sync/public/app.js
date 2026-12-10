const byId = id => document.getElementById(id);
const date = new Intl.DateTimeFormat("zh-CN", { month: "numeric", day: "numeric", hour: "numeric", minute: "numeric" });
const percent = value => `${Math.round(value * 10) / 10}%`;
const names = {
  claude: "Claude Code", codex: "Codex", cursor: "Cursor", antigravity: "Antigravity", gemini: "Gemini",
  copilot: "GitHub Copilot", devin: "Devin", grok: "Grok", kiro: "Kiro", zai: "Z.ai",
  commandCode: "Command Code", tokenHarbor: "Token Harbor",
};
const labels = {
  session: "会话额度", weekly: "周额度", daily: "日额度", sonnet: "Sonnet 周额度", fable: "Fable 周额度",
  sparkSession: "Spark 会话", sparkWeekly: "Spark 周额度", totalUsage: "总用量", autoUsage: "Auto 用量",
  apiUsage: "API 用量", credits: "点数", chat: "对话", completions: "补全", claudePool: "Claude 额度",
  claudePoolWeekly: "Claude 周额度", argonWeekly: "Argon 周额度", webSearches: "网页搜索", freeTrial: "试用",
};
const roleNames = { collector: "采集端", viewer: "查看端", hybrid: "采集与查看" };
const alertNames = {
  critical: "周额度即将耗尽", high: "周用量偏高", low48: "周用量偏低", low24: "重置前周用量偏低",
  authentication: "Agent 需要重新登录", offline: "设备离线",
};
const failureNames = {
  authentication: "需要重新登录", transient: "暂时无法刷新", rateLimited: "请求受限",
  invalidResponse: "无法读取提供商响应", storage: "无法读取本地登录状态",
};
const week = 7 * 86_400_000;
let pendingPair = null;
let model = null;
let etag = null;
let refreshTask;
let sessionGeneration = 0;
let subscription;
let registration;
let publicKey;
let pushAttached = false;

function node(tag, value, className) {
  const element = document.createElement(tag);
  if (value !== undefined && value !== null) element.textContent = value;
  if (className) element.className = className;
  return element;
}

function status(message) {
  byId("status").textContent = message;
  byId("status").hidden = !message;
}

async function request(path, method = "GET", payload, headers = {}) {
  const response = await fetch("/v1" + path, {
    method, cache: "no-store", headers: payload ? { ...headers, "Content-Type": "application/json" } : headers,
    body: payload ? JSON.stringify(payload) : undefined,
  });
  if (response.status === 304) return { response };
  const value = await response.json();
  if (!response.ok) {
    const error = new Error(value.error);
    error.status = response.status;
    throw error;
  }
  return { response, value };
}

function errorText(error) {
  return ({
    invalid_login: "账号或密码有误。", try_later: "请求过于频繁，请稍后重试。",
    pairing_expired: "配对码已失效，请在 Mac 上重新生成。", invalid_pairing: "请输入有效的配对码。",
    invalid_settings: "检查时区和阈值。即将耗尽阈值须不低于偏高阈值，24 小时阈值须不低于 48 小时阈值。",
    sign_in_required: "登录已过期，请重新登录。", push_failed: "推送服务拒绝了测试请求，请重新开启通知后再试。",
    push_unavailable: "服务端尚未配置 Web Push。", subscription_conflict: "此浏览器已有其他账号的通知订阅，请先取消旧订阅。",
    NotAllowedError: "系统没有授予通知权限。请在浏览器或系统设置中开启。"
  })[error.name === "Error" ? error.message : error.name] || "请求失败，请稍后重试。";
}

async function action(button, run) {
  if (button.disabled) return;
  button.disabled = true;
  status("");
  try { await run(); } catch (error) { status(errorText(error)); }
  finally { button.disabled = false; }
}

function showLogin() {
  sessionGeneration += 1;
  model = null;
  etag = null;
  pushAttached = false;
  subscription = undefined;
  if (historyDialog.open) historyDialog.close();
  byId("login").hidden = false;
  byId("dashboard").hidden = true;
  byId("account-bar").hidden = true;
  byId("account").textContent = "";
  byId("devices").replaceChildren();
  byId("alerts").replaceChildren();
  byId("rule-form").reset();
  resetPair();
}

function refresh() {
  if (refreshTask) return refreshTask;
  const generation = sessionGeneration;
  refreshTask = (async () => {
    try {
      const { response, value } = await request("/dashboard", "GET", undefined, etag ? { "If-None-Match": etag } : {});
      if (generation !== sessionGeneration) return;
      if (value) {
        const newSession = model?.account !== value.account;
        model = value;
        etag = response.headers.get("ETag");
        render();
        if (newSession) {
          const pendingCode = new URLSearchParams(location.hash.slice(1)).get("pair");
          byId("pair").hidden = !pendingCode;
          if (pendingCode) byId("pair-form").elements.code.value = pendingCode;
          setupPush(generation).catch(() => {
            if (generation === sessionGeneration) byId("push-status").textContent = "暂时无法连接通知服务。";
          });
        }
      } else if (model) {
        renderDevices();
      }
    } catch (error) {
      if (generation !== sessionGeneration) return;
      if (error.status === 401) showLogin();
      else {
        if (!model) byId("login").hidden = false;
        status(errorText(error));
      }
    }
  })().finally(() => { refreshTask = undefined; });
  return refreshTask;
}

function render() {
  byId("login").hidden = true;
  byId("dashboard").hidden = false;
  byId("account-bar").hidden = false;
  byId("account").textContent = model.account;
  const count = model.devices.filter(device => device.role !== "viewer" && !device.signedOutAt).length;
  byId("summary").textContent = count ? `${count} 台采集设备` : "在 Mac 客户端登录并开启同步，即可在这里查看用量。";
  renderDevices();
  const list = byId("alerts");
  list.replaceChildren();
  for (const alert of model.alerts.slice(0, 20)) {
    const item = node("div", null, "event");
    const details = [alert.deviceName, names[alert.provider], labels[alert.kind]];
    if (alert.usedPercent !== null) details.push(`已用 ${percent(alert.usedPercent)}`);
    details.push(date.format(alert.createdAt));
    item.append(node("h3", alertNames[alert.type] || alert.type), node("small", details.filter(Boolean).join(" · ")));
    list.append(item);
  }
  if (!list.children.length) list.append(node("p", "暂无提醒", "muted"));
  if (!byId("settings").open) fillRules();
}

function renderDevices() {
  const root = byId("devices");
  // Keep keyboard focus on the current device control during background refreshes.
  if (root.contains(document.activeElement)) return;
  root.replaceChildren();
  for (const device of model.devices) {
    const article = node("article", null, "card");
    const header = node("header", null, "device-head");
    const meta = node("div", null, "meta");
    const stale = Boolean(device.signedOutAt) || (device.role !== "viewer" && Date.now() -
      (device.lastSeenAt ?? device.createdAt) > 45 * 60_000);
    const detail = [roleNames[device.role]];
    if (device.id === model.monitorDeviceId) detail.push("提醒来源");
    if (device.signedOutAt) detail.push("已退出同步");
    else if (device.role !== "viewer") {
      detail.push(stale ? "离线" : device.lastSeenAt ? `上报于 ${date.format(device.lastSeenAt)}` : "等待首次上报");
    }
    meta.append(node("h2", device.name), node("small", detail.join(" · "), stale ? "warning" : ""));
    const revoke = node("button", "解除配对", "quiet danger");
    revoke.addEventListener("click", () => action(revoke, async () => {
      if (!confirm(`解除 ${device.name} 的配对并删除该设备的云端数据？`)) return;
      await request(`/devices/${device.id}`, "DELETE");
      revoke.blur();
      await refresh();
    }));
    header.append(meta, revoke);
    article.append(header);
    if (device.providers.length) {
      const grid = node("div", null, "device-body provider-grid");
      for (const provider of device.providers) grid.append(providerCard(device, provider, stale));
      article.append(grid);
    }
    root.append(article);
  }
}

function providerCard(device, provider, offline) {
  const card = node("section", null, "provider");
  card.append(node("h3", names[provider.provider] || provider.provider));
  const stale = provider.fetchedAt && (offline || Date.now() - provider.fetchedAt > 90 * 60_000 || provider.failure);
  if (provider.failure) card.append(node("small", failureNames[provider.failure], "warning"));
  if (provider.fetchedAt) card.append(node("p", `${stale ? "旧数据 · " : ""}采集于 ${date.format(provider.fetchedAt)}`, "muted"));
  for (const quota of provider.windows) {
    const label = labels[quota.kind] || quota.kind;
    const line = node("div", null, "quota");
    const heading = node("div", null, "quota-head");
    heading.append(node("span", label), node("strong", `已用 ${percent(quota.usedPercent)}`));
    const meter = node("progress", null, quota.usedPercent >= 85 ? "high" : "");
    meter.max = 100;
    meter.value = Math.min(100, Math.max(0, quota.usedPercent));
    meter.setAttribute("aria-label", label);
    line.append(heading, meter);
    if (quota.resetsAt) line.append(node("small", `${date.format(quota.resetsAt)} 重置`));
    const length = quota.startsAt ? quota.resetsAt - quota.startsAt : week;
    if (quota.resetsAt && ["weekly", "sonnet", "fable", "sparkWeekly", "claudePoolWeekly", "argonWeekly"].includes(quota.kind) &&
        length >= 6 * 86_400_000 && length <= 8 * 86_400_000) {
      const button = node("button", "近 7 天", "quiet");
      button.addEventListener("click", () => action(button, () => showHistory(device, provider, quota)));
      line.append(node("br"), button);
    }
    card.append(line);
  }
  if (provider.billing) {
    const bill = provider.billing;
    const text = bill.kind === "credits" ? `剩余点数 ${bill.remainingCredits}` :
      `额外用量 ${bill.currencyCode} ${bill.usedAmount}${bill.kind === "bounded" ? ` / ${bill.limitAmount}` : ""}`;
    card.append(node("small", text));
  }
  if (provider.resets?.availableCount) {
    card.append(node("p", `可用额度重置次数 ${provider.resets.availableCount}`, "muted"));
  }
  if (!provider.windows.length && !provider.billing && !provider.resets && !provider.failure) {
    card.append(node("p", "当前未返回可展示的额度。", "muted"));
  }
  return card;
}

const historyDialog = document.createElement("dialog");
const historyTitle = node("h2");
historyTitle.id = "history-title";
historyDialog.setAttribute("aria-labelledby", historyTitle.id);
const historyCaption = node("p", "", "muted");
const chart = node("canvas");
chart.width = 640;
chart.height = 184;
chart.setAttribute("role", "img");
const closeHistory = node("button", "关闭", "quiet");
closeHistory.addEventListener("click", () => historyDialog.close());
historyDialog.append(historyTitle, historyCaption, chart, closeHistory);
document.body.append(historyDialog);

async function showHistory(device, provider, quota) {
  const generation = sessionGeneration;
  const query = new URLSearchParams({ deviceId: device.id, provider: provider.provider, kind: quota.kind });
  const { value: { points } } = await request(`/history?${query}`);
  if (generation !== sessionGeneration) return;
  historyTitle.textContent = `${names[provider.provider]} · ${labels[quota.kind]}`;
  historyCaption.textContent = points.length
    ? `${date.format(points[0].at)} 至 ${date.format(points.at(-1).at)} · 最新已用 ${percent(points.at(-1).usedPercent)}`
    : "还没有历史数据。";
  chart.hidden = !points.length;
  historyDialog.showModal();
  if (!points.length) return;
  chart.setAttribute("aria-label", historyCaption.textContent);
  const ctx = chart.getContext("2d");
  ctx.clearRect(0, 0, chart.width, chart.height);
  const css = getComputedStyle(chart);
  ctx.font = "15px sans-serif";
  ctx.strokeStyle = css.getPropertyValue("--line").trim();
  ctx.fillStyle = css.getPropertyValue("--muted").trim();
  const plot = { left: 52, top: 14, width: chart.width - 65, height: chart.height - 31 };
  for (const level of [0, 50, 100]) {
    const y = plot.top + plot.height * (1 - level / 100);
    ctx.fillText(`${level}%`, 3, y + 5);
    ctx.beginPath();
    ctx.moveTo(plot.left, y);
    ctx.lineTo(plot.left + plot.width, y);
    ctx.stroke();
  }
  ctx.strokeStyle = css.color;
  ctx.fillStyle = css.color;
  ctx.lineWidth = 2.5;
  const begin = points[0].at;
  const length = Math.max(points.at(-1).at - begin, 3_600_000);
  let previous;
  for (const point of points) {
    const x = plot.left + plot.width * (point.at - begin) / length;
    const y = plot.top + plot.height * (1 - Math.min(100, Math.max(0, point.usedPercent)) / 100);
    if (previous && Math.abs(previous.resetsAt - point.resetsAt) <= 120_000 && point.at - previous.at <= 2 * 3_600_000) {
      ctx.beginPath();
      ctx.moveTo(previous.x, previous.y);
      ctx.lineTo(x, y);
      ctx.stroke();
    }
    ctx.beginPath();
    ctx.arc(x, y, 2, 0, Math.PI * 2);
    ctx.fill();
    previous = { ...point, x, y };
  }
}

function fillRules() {
  const form = byId("rule-form");
  const source = form.elements.monitorDeviceId;
  source.replaceChildren(new Option(model.monitorDeviceId ? "选择提醒来源" : "自动选择第一台采集设备", ""));
  for (const device of model.devices.filter(device => device.role !== "viewer" && !device.signedOutAt)) source.add(new Option(device.name, device.id));
  source.value = model.monitorDeviceId || "";
  for (const [key, value] of Object.entries(model.rules)) {
    if (typeof value === "boolean") form.elements[key].checked = value;
    else form.elements[key].value = value;
  }
}

function resetPair() {
  pendingPair = null;
  byId("pair-confirm").hidden = true;
  byId("pair-form").hidden = false;
}

byId("login-form").addEventListener("submit", event => {
  event.preventDefault();
  const form = event.currentTarget;
  action(event.submitter, async () => {
    const account = form.elements.account.value.trim().toLowerCase();
    const password = form.elements.password.value;
    if (account.includes("@")) {
      await request("/login", "POST", { email: account, key: password });
    } else {
      const { value: { salt } } = await request("/account/salt", "POST", { account });
      if (!/^[a-f0-9]{32}$/.test(salt)) throw new Error("invalid_login");
      const bytes = new TextEncoder().encode(password);
      if (bytes.length > 256) throw new Error("invalid_login");
      const key = await crypto.subtle.importKey("raw", bytes, "PBKDF2", false, ["deriveBits"]);
      const bits = await crypto.subtle.deriveBits({
        name: "PBKDF2", hash: "SHA-256", iterations: 600_000,
        salt: Uint8Array.from(salt.match(/../g), byte => Number.parseInt(byte, 16)),
      }, key, 256);
      const verifier = Array.from(new Uint8Array(bits), byte => byte.toString(16).padStart(2, "0")).join("");
      await request("/login", "POST", { account, verifier });
    }
    form.reset();
    await refresh();
  });
});
byId("logout").addEventListener("click", event => action(event.currentTarget, async () => {
  await request("/logout", "POST");
  localStorage.removeItem("ai-usage-push-account");
  showLogin();
}));
byId("refresh").addEventListener("click", event => action(event.currentTarget, refresh));
byId("pair-form").addEventListener("submit", event => {
  event.preventDefault();
  const form = event.currentTarget;
  action(event.submitter, async () => {
    pendingPair = (await request("/pairing-lookup", "POST", { code: form.elements.code.value })).value;
    byId("pair-detail").textContent = `${pendingPair.name} · ${roleNames[pendingPair.role]}`;
    byId("pair-confirm").hidden = false;
    form.hidden = true;
    byId("approve").focus();
  });
});
byId("approve").addEventListener("click", event => action(event.currentTarget, async () => {
  if (!pendingPair) return;
  await request(`/pairings/${pendingPair.code}`, "POST", {});
  resetPair();
  byId("pair-form").reset();
  history.replaceState(null, "", location.pathname);
  status("已确认配对。Mac 完成连接后会出现在设备列表。");
  await refresh();
}));
byId("cancel-pair").addEventListener("click", resetPair);
byId("settings").addEventListener("toggle", () => {
  if (!byId("settings").open && model) fillRules();
});
byId("rule-form").addEventListener("submit", event => {
  event.preventDefault();
  const form = event.currentTarget;
  action(event.submitter, async () => {
    const rules = {};
    for (const [key, value] of Object.entries(model.rules)) {
      const input = form.elements[key];
      rules[key] = typeof value === "boolean" ? input.checked : typeof value === "number" ? input.valueAsNumber : input.value.trim();
    }
    await request("/settings", "PUT", { rules, monitorDeviceId: form.elements.monitorDeviceId.value || null });
    status("提醒设置已保存。");
    await refresh();
    if (model) fillRules();
  });
});
for (const timeZone of Intl.supportedValuesOf?.("timeZone") || ["Asia/Shanghai", "Asia/Tokyo", "America/Los_Angeles", "Europe/London"]) {
  byId("time-zones").append(new Option(timeZone, timeZone));
}

function paintPush() {
  const enabled = pushAttached && Boolean(subscription);
  byId("push-on").hidden = enabled;
  byId("push-test").hidden = !enabled;
  byId("push-off").hidden = !enabled;
  byId("push-status").textContent = enabled ? "这台设备已开启通知。" : "允许后，这台设备会收到此账号的用量提醒。";
}

async function setupPush(generation) {
  byId("push-status").textContent = "正在检查浏览器通知支持。";
  for (const id of ["push-on", "push-off", "push-test"]) byId(id).hidden = true;
  const { value } = await request("/config");
  if (generation !== sessionGeneration) return;
  if (!value.vapidPublicKey) {
    byId("push-status").textContent = "服务端尚未配置 Web Push。";
    return;
  }
  if (/iPhone|iPad|iPod/.test(navigator.userAgent) && !matchMedia("(display-mode: standalone)").matches && !navigator.standalone) {
    byId("push-status").textContent = "在 Safari 的分享菜单选择「添加到主屏幕」，从主屏幕打开后开启通知。";
    return;
  }
  if (!("serviceWorker" in navigator) || !("PushManager" in window) || !("Notification" in window)) {
    byId("push-status").textContent = "当前浏览器不支持 Web Push。";
    return;
  }
  const key = value.vapidPublicKey.replaceAll("-", "+").replaceAll("_", "/");
  publicKey = Uint8Array.from(atob(key.padEnd(Math.ceil(key.length / 4) * 4, "=")), char => char.charCodeAt(0));
  await navigator.serviceWorker.register("/sw.js");
  const ready = await navigator.serviceWorker.ready;
  const existing = await ready.pushManager.getSubscription();
  if (generation !== sessionGeneration) return;
  registration = ready;
  subscription = existing;
  pushAttached = false;
  paintPush();
  if (subscription && localStorage.getItem("ai-usage-push-account") === model.account) {
    await request("/subscriptions", "POST", subscription.toJSON());
    if (generation !== sessionGeneration) return;
    pushAttached = true;
    paintPush();
  }
}

byId("push-on").addEventListener("click", event => action(event.currentTarget, async () => {
  subscription ??= await registration.pushManager.subscribe({ userVisibleOnly: true, applicationServerKey: publicKey });
  await request("/subscriptions", "POST", subscription.toJSON());
  localStorage.setItem("ai-usage-push-account", model.account);
  pushAttached = true;
  paintPush();
}));
byId("push-off").addEventListener("click", event => action(event.currentTarget, async () => {
  await request("/subscriptions", "DELETE", { endpoint: subscription.endpoint });
  localStorage.removeItem("ai-usage-push-account");
  await subscription.unsubscribe();
  subscription = undefined;
  pushAttached = false;
  paintPush();
}));
byId("push-test").addEventListener("click", event => action(event.currentTarget, async () => {
  await request("/subscriptions/test", "POST", { endpoint: subscription.endpoint });
  status("推送服务已接受测试请求。");
}));

setInterval(() => { if (model && !document.hidden) refresh(); }, 60_000);
document.addEventListener("visibilitychange", () => { if (!document.hidden) refresh(); });
refresh();
