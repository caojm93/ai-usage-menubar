# AI Usage 云同步

Mac mini 使用已登录的本机 Agent 读取配额并上报到自管的 Cloudflare Worker。手机和电脑使用同一个云同步账号查看数据，Worker 按供应商的实际重置周期发送周用量提醒。

Worker 同时托管 API 和 PWA，D1 保存账号会话、设备、最新快照、最近 30 天的小时历史和提醒。Cron 每 15 分钟检查周期临期、采集设备离线和待重试的推送。Mac 查看端每分钟拉取一次，支持 ETag。Agent 的 OAuth token、Cookie、API key、原始响应、错误详情和工作内容均留在本机。

## Cloudflare 部署

在 Cloudflare 和 Wrangler 中使用同一账号。需要 Node.js 22.12 或更新版本。

```sh
cd cloud-sync
npm ci
npx wrangler login
npx wrangler d1 create ai-usage-sync
npm run vapid
```

将 D1 返回的 ID 填入 `wrangler.toml` 的 `database_id`。先应用远程迁移，再部署 Worker。已有部署也可以直接按这两步升级。若尚未启用 `workers.dev` 子域名，按 Wrangler 的提示设置。

```sh
npx wrangler d1 migrations apply DB --remote
npm run deploy
npx wrangler secret put VAPID_PUBLIC_KEY
npx wrangler secret put VAPID_PRIVATE_KEY
npx wrangler secret put VAPID_SUBJECT
```

将 VAPID 公钥、私钥分别填入对应的 secret，联络地址填写为 `mailto:you@example.com`。发布后保留同一对 VAPID 密钥，以便已订阅设备继续接收通知。已有旧账号的部署应保留 `SYNC_ACCOUNTS` secret。

- [Cloudflare Workers 静态资源与 API 路由](https://developers.cloudflare.com/workers/static-assets/routing/worker-script/)
- [Cloudflare Cron Triggers](https://developers.cloudflare.com/workers/configuration/cron-triggers/)

## 注册和同步

1. 在 Mac mini 打开 AI Usage 菜单栏的「设置 → 云同步 → 注册」，输入账号名和至少 12 个字符的密码，点击「注册并开启同步」。账号名用 3–32 位英文数字、字母、下划线或连字符，以字母或数字开头。
2. 在其他 Mac 的同一位置点击「登录」，输入同一个账号和密码，点击「登录并开启同步」。需要只显示远程设备时，在「高级设置」里选择「查看远程用量」。连接自管服务时，在这里填写自己的 Worker HTTPS 地址。
3. 默认角色可采集本机用量并查看同账号的设备。退出登录停止这台 Mac 上报并撤销它的密钥，云端历史保留。同一台 Mac 登录同账号后继续使用原设备记录。不同账号分别存储设备、历史和提醒。
4. 旧账号可以在 Mac 客户端输入原邮箱和登录密钥。保留已有账号和设备的数据时，使用原账号登录。

注册和登录时客户端使用每个账号独立的随机盐，以 PBKDF2-HMAC-SHA256 派生验证值，Worker 只存验证值的哈希。[密码存储参数](https://cheatsheetseries.owasp.org/cheatsheets/Password_Storage_Cheat_Sheet.html)

## 通知与手机查看

- 在 Mac 的云同步设置开启「Mac 系统通知」。原生提醒依赖 AI Usage 在后台运行。
- 可用手机浏览器查看同账号的用量并开启 Web Push。在 iPhone 或 iPad 上，用 Safari 的「分享 → 添加到主屏幕」，再打开主屏幕图标登录、开启通知并发送测试提醒。Web Push 需要 iOS 或 iPadOS 16.4 或更新版本。[Apple Web Push 说明](https://developer.apple.com/documentation/usernotifications/sending-web-push-notifications-in-web-apps-and-browsers)
- 网页「提醒设置」可选定采集 Mac、调整阈值和时区。从网页解除设备授权时会同时删除该设备的云端数据。网页登录有效期为 30 天。

## 默认提醒规则

- **偏高**。已用达到 85% 且距重置超过 24 小时，或周期已过 15% 且已用比例高出采集时的周期进度 25 个百分点以上。已用达到 95% 时发即将耗尽提醒。每个额度周期按严重程度去重。
- **偏低**。距重置 24–48 小时且已用低于 35%，或距重置不足 24 小时且已用低于 60%。这两个阶段各发一次。默认仅在 Asia/Shanghai 09:30–21:30 发送偏低提醒。
- **设备状态**。采集设备连续 45 分钟未上报时提醒离线。同一 Agent 连续两次采集返回认证失败时提醒重新登录。
- **实时性**。采集成功的读数出现实质变化时上报，无变化时每 10 分钟发送一次心跳。在已登录设备离线、采集失败、样本过旧或额度已重置时，规则会跳过当前用量判断。

## 本地验证

```sh
npm ci
npx wrangler d1 migrations apply DB --local
npm run dev
```

在浏览器打开 `http://127.0.0.1:8787`。Mac App 也可用这个本机地址配对。把两个测试账号的哈希合并写入 `.dev.vars` 中的 `SYNC_ACCOUNTS`，再执行以下检查。集成测试使用临时测试账号的邮箱及原始登录密钥，格式为 JSON 对象。测试会修改这些账号的提醒设置。

```sh
npm run check
npm test
SYNC_TEST_KEYS=/path/to/test-login-keys.json npm test
```
