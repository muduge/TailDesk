# TailDesk 短 ID 与管理后台（隐藏路径 `lg051222`）

本文档记录 2026-12-16 上线的两条云端能力：**短 ID** 与 **单管理员后台**。实现全部位于 `cloud/cf-worker`，不依赖第三方运行时包，页面不引用任何外网资源。

## 1. D1 迁移

- 迁移文件：[migrations/20261216_shortid_operator.sql](migrations/20261216_shortid_operator.sql)
- 历史登录回填：[migrations/20261216_backfill_last_login.sql](migrations/20261216_backfill_last_login.sql)（把 `td_accounts.last_login` 从 `td_sessions.created_at` 回填，仅影响老账号展示）
- `schema.sql` 已同步新表结构，本地 `node:sqlite` 测试直接使用。

新增表：

| 表 | 用途 | 关键字段 |
| --- | --- | --- |
| `short_ids` | 9 位数字短 ID ↔ 完整 tailcat 地址 | `short_id PK`、`address UNIQUE`、`name`、`platform`、`owner`、`created_at`、`updated_at`、`last_seen` |
| `operator` | 唯一管理员（CHECK `id = 1`） | `username`、`password_hash`、`password_salt`、`iterations`、`totp_secret`、`totp_last_step`、`failed_attempts`、`locked_until`、`updated_at` |
| `op_sessions` | 管理后台会话（只存 token 的 SHA-256） | `token_hash PK`、`username`、`expires_at`、`created_at`、`last_seen_at` |
| `op_audit_log` | 审计日志 | `id`、`actor`、`action`、`target_type`、`target_id`、`detail`、`ip`、`ua`、`created_at` |
| `op_user_flags` | 普通用户禁用 / 软删标记（不改 `td_accounts` 既有语义） | `username PK`、`disabled`、`deleted_at`、`updated_at` |

`td_accounts` 追加一列 `last_login INTEGER NOT NULL DEFAULT 0`（用户成功登录时更新，管理后台展示用）。

## 2. 短 ID

客户端无需 CORS（原生 HTTP）。`/api/shortid/*` 不返回任何 CORS 允许头。

### `POST /api/shortid/claim`（需要普通用户 Bearer token）

请求：`{ "address": "tc...", "name": "...", "platform": "windows|android|linux|macos" }`

- `address`：去首尾空白后以 `tc` 开头、长度 20–2000、不能含空白/控制字符。
- `name`：可选，字符串，≤128 字符。
- `platform`：可选，小写后匹配 `^[a-z0-9_-]{0,32}$`。
- 行为：同一 `address` 永远返回同一个 `short_id`；同账号重复上报幂等，只刷新 `name/platform/last_seen`。不同账号上报同一地址会更新 `owner` 并记 `shortid.rebind` 审计（原归属→新归属）。
- 新地址：CSPRNG 生成 `[100000000, 999999999]` 的 9 位数字（拒绝采样），查重后插入；主键/地址唯一约束冲突时重试或回退到已有绑定。
- 限流：每账号每滚动小时最多 60 次（按 `op_audit_log` 中 `shortid.claim/rebind` 计数），超出 429 + `Retry-After: 3600`。
- 返回：`{ "short_id": "123456789", "address": "tc..." }`。

### `GET /api/shortid/resolve?id=...`（公开）

- `id` 允许空格/连字符，规范化后必须是 9 位数字，否则 `400 {"error":"bad id"}`。
- 查到：`200 {"short_id","address","name","platform"}`，响应头 `Cache-Control: public, max-age=60`；只返回这四个白名单字段。
- 查不到：`404 {"error":"not found"}`。
- 限流：每 IP 每分钟 60 次（isolate 内存固定窗口），超出 429 + `Retry-After`。

## 3. 管理后台接口（前缀 `/api/lg051222/`）

- 页面：`GET /lg051222` 与 `/lg051222/` → Worker 直接返回自包含 HTML（`Content-Type: text/html; charset=utf-8`、`Cache-Control: no-store`、`X-Robots-Tag: noindex, nofollow`、CSP 等安全头）。页面不放在 `public/`，避免静态资源层抢先返回丢头。
- `public/robots.txt`（Worker 亦有 `GET /robots.txt` 兜底）Disallow `/lg051222` 与 `/api/lg051222/`。

认证模型：

- 唯一管理员 `lg051222`；密码 PBKDF2-SHA256 100000 次迭代 + 16 字节随机盐（与普通账号同格式，base64 存储）。
- 图片验证码（登录第一道关卡，`src/captcha.js`）：服务端生成 160×56 PNG 位图（内置 5×7 点阵字体、随机旋转/字号/颜色、3~5 条干扰曲线 + 噪点），答案用 AES-256-GCM 加密进令牌（`code|exp|nonce`，3 分钟过期，密钥来自 Worker secret `CAPTCHA_SECRET`）；无状态、不写 D1。**只签名不加密是不行的** —— 令牌里的明文答案会被直接解出来。
- TOTP 标准 RFC 6238（`src/totp.js`）：HMAC-SHA1、30s、6 位、±1 步窗口；`totp_last_step` 拒绝同时间步重放。
- 二要素可选：`operator.totp_secret` 为空 = 二要素关闭，登录只要「密码 + 图片验证码」；非空时再要 6 位动态码或一次性恢复码。后台「账户安全」页可一键重新启用。
- 失败锁定：连续 5 次（验证码错/过期、密码错、TOTP 错、重放）锁 15 分钟（`operator.failed_attempts/locked_until`）；锁定期内正确凭据也 429。
- 会话 Cookie：`tdop=<token>; Path=/; HttpOnly; Secure; SameSite=Strict; Max-Age=7200`；库里只存 `SHA-256(token)`；2 小时有效，活跃时（距上次续期 ≥30 分钟）滑动续期并重发 Cookie。
- 写操作（非 GET）：要求 `X-Requested-With: taildesk-operator` 或同站 `Origin`/`Referer`，否则 403。
- 响应全部 `Cache-Control: no-store`、`X-Robots-Tag: noindex, nofollow`；输出字段白名单，不返回 `password_hash/salt/totp_secret/token`。
- 不开放跨域：`/api/lg051222/*`、`/api/shortid/*` 的 OPTIONS 返回 405 且无 CORS 允许头；既有接口 CORS 行为不变。

| 方法 | 路径 | 说明 |
| --- | --- | --- |
| GET | `/captcha` | 公开；`{token,image:"data:image/png;base64,...",mime,width,height,expires_in,twofa_enabled}`，`Cache-Control: no-store`；按 IP 120 次/分钟限流 |
| POST | `/login` | `{password, captcha, captcha_token, totp?\|recovery?}` → `{ok:true,username,expires_at}` + Set-Cookie；无需 Cookie，但校验同源/CSRF 头。验证码错 → 401 `{error:'captcha'}`，过期 → 401 `{error:'captcha_expired'}`（都计入失败次数） |
| POST | `/logout` | 删除当前会话并清 Cookie |
| POST | `/bootstrap` | `{token,password,totp_secret?}`；token 与 Worker secret `OP_BOOTSTRAP` 比对；仅在 `operator` 无行时可用，成功后重复调用 409 |
| GET | `/me` | `{username:'lg051222', twofa_enabled}` |
| POST | `/password` | `{old_password,new_password}`；新密码 12–256 位；成功后失效其它会话、保留当前会话 |
| GET | `/stats` | 用户总数（不含软删）/禁用数/已删除数、设备总数、在线设备数、今日新增（北京时间）、最近登录 8 条、设备平台分布、各平台最新版本 |
| GET | `/users?q=&page=&page_size=` | 非软删用户分页；项：`id(=username)/username/created_at/last_login/disabled/deleted/deleted_at/totp_enabled/device_count` |
| GET | `/users/:id` | 用户详情 + 该用户设备列表（含 `online`） |
| POST | `/users/:id/disable` | 需 `{confirm:true}`；写 `op_user_flags.disabled=1`，删除其全部 `td_sessions` |
| POST | `/users/:id/enable` | 恢复 `disabled=0`；已软删用户 409 |
| POST | `/users/:id/reset-password` | 需 `confirm:true`；生成 16 位随机临时密码，仅此响应明文返回一次；更新 hash/salt、删其 sessions、审计不记录明文 |
| POST | `/users/:id/reset-totp` | 需 `confirm:true`；清空 `totp_secret/totp_enabled/totp_last_step`，删其 sessions |
| DELETE | `/users/:id` | 需 `confirm:true`；软删：`disabled=1`+`deleted_at`、清 TOTP、删 sessions；设备与地址簿保留 |
| GET | `/devices?q=&page=&page_size=` | 非软删用户的设备分页；项带 `id`（`base64url(JSON [username, device_id])`，用于解绑）与 `online` |
| DELETE | `/devices/:id` | 需 `confirm:true`；按 `(username, device_id)` 精确硬删一行并审计（`:id` 为列表返回的 `id`） |
| GET | `/audit?page=&page_size=&action=&actor=` | 审计分页，`action` 前缀过滤（如 `user.`、`op.login.fail`） |
| GET | `/releases` | 只读；`{platforms:{windows,android,linux,macos}}`，复用 `releases.js` 的 R2 文件名规则选最新版 |
| GET | `/shortids?q=&page=&page_size=` | 短 ID 分页（短 ID/地址/名称/平台/归属账号） |
| GET | `/shortids/resolve?address=` | 管理端按完整地址查绑定 |
| DELETE | `/shortids/:short_id` | 需 `confirm:true`；解绑并审计 `shortid.unbind` |

补充：`auth.js` 的 `requireAuth` 与 `login` 现在会检查 `op_user_flags`：被禁用/软删的普通用户登录返回 401、已有 Bearer token 也失效。`index.js` 原 `/api/update/latest` 引用了未定义的 `compareVersionTuple`（潜在 ReferenceError），已随 `releases.js` 重构修复。

审计动作：`op.bootstrap(.fail)`、`op.login.success/fail`（原因 `bad_password`/`bad_totp`/`totp_replay`/`locked`/`captcha_expired`/`bad_captcha_missing|mismatch|malformed|reused`）、`op.login.lock`（触发锁定的那次）、`op.logout`、`op.password.change/fail`、`user.disable/enable/reset_password/reset_totp/delete`、`device.delete`、`shortid.claim/rebind/unbind`。

## 4. 管理员凭据初始化

- 凭据文件：`D:\taildesk\secrets\operator-credentials.txt`（UTF-8，未入库；包含后台地址、用户名 `lg051222`、密码、TOTP Base32 secret、otpauth URL、生成时间）。
- Worker secret：`OP_BOOTSTRAP` 已通过 `wrangler secret put OP_BOOTSTRAP`（stdin）上传；`operator` 表已有唯一一行后，bootstrap 接口不可再初始化（有效 token 返回 409，无 token 返回 403）。
- Worker secret `CAPTCHA_SECRET`（32 字节 hex，本机保存在 `D:\taildesk\secrets\captcha-secret.txt`）：缺它时 `/captcha` 与登录都返回 503 `captcha not configured`（宁可后台进不去，也不裸奔成只有密码）。重新生成：`node scripts/gen-captcha-secret.mjs` 然后 `Get-Content -Raw D:\taildesk\secrets\captcha-secret.txt | npx wrangler secret put CAPTCHA_SECRET`。
- 不要把凭据文件内容复制进仓库、聊天或日志。

## 5. 本地测试

```powershell
cd D:\taildesk\cloud\cf-worker
$env:PATH="D:\nodejs;$env:PATH"
node scripts/build-page.mjs          # 由 src/operator-page.html 生成 src/operator-page.js
node test/local-smoke.mjs            # 既有 204 项
node test/captcha-smoke.mjs          # 验证码：PNG 结构/字符集/加解密/过期/篡改/一次性
node test/operator-smoke.mjs         # 短 ID + 管理后台 243 项（node:sqlite 模拟 D1 + mock R2）
node test/operator-recovery-smoke.mjs # 恢复码 + 二要素开关 63 项
# 或一次性：npm test
```

冒烟测试里用 `test/captcha-helper.mjs` 以同一个 `CAPTCHA_SECRET` 解开令牌拿答案 —— 生产前端只拿得到密文，所以**不需要**在生产代码里留 debug 后门。

`test/operator-smoke.mjs` 用固定测试凭据（非线上凭据）覆盖：bootstrap 一次性、登录 401/5 次锁定 429、TOTP 重放拒绝、±1 步窗口（测试侧用 Node crypto 独立生成 TOTP 与 Worker WebCrypto 互验）、Cookie 属性、滑动续期、未登录 401、普通用户 token 401、CSRF/同源校验、stats/users/devices/audit/releases/shortids、禁用/启用/重置密码/重置 TOTP/软删、设备精确解绑、claim 幂等/换绑/60 次每小时限流、resolve 规范化/白名单/缓存头/60 次每分钟限流、管理端解绑短 ID、审计字段白名单与敏感信息排查。

## 6. 线上验证

`test/online-check.mjs`（从本地凭据文件读取密码/TOTP，只输出 PASS/FAIL 与计数，不打印秘密）：

> 登录已加图片验证码，脚本需要 `CAPTCHA_SECRET`：设置环境变量 `$env:CAPTCHA_SECRET` 或加 `--captcha-secret <hex>`（缺了会直接报错退出）。

```powershell
node test/online-check.mjs --phase pre  --base https://taildesk.muduge.cc.cd  # 匿名页面 + 未登录 401 + 失败 5 次锁定 429
# 在 D1 清除测试造成的锁定：
#   wrangler d1 execute taildesk-db --remote --command "UPDATE operator SET failed_attempts=0, locked_until=0 WHERE id=1"
node test/online-check.mjs --phase main --base https://taildesk.muduge.cc.cd  # 正确登录 + 全部接口 + 短 ID 全链路 + 软删临时用户 + 登出
```

- 2026-12-16 实测：pre 22 项、main 38 项全部 PASS；页面/接口/短 ID 均在 `https://taildesk.muduge.cc.cd` 验证通过。
- 2026-12-16 加验证码后：`node test/captcha-online.mjs --phase main|lock`（20 + 8 项 PASS）覆盖 PNG 结构、正确/错误验证码、过期/篡改令牌、连续 5 次锁定；`online-check.mjs` 已自动配验证码，main 38 项仍全 PASS。Deploy Version ID `07a52c78-3164-44c6-a2de-4c71a5945bde`（首个验证码版本 `40724772-c0bd-46b0-b8c0-7151febf4f5c`）。
- `--phase main` 会创建临时用户 `zzverify<ts>` 并通过管理接口软删；本次验证后已用 D1 删除该测试用户的 `td_accounts/td_sessions/op_user_flags/td_devices/td_addressbook` 行（审计日志保留），并清空 `op_sessions`。

## 7. 页面设计

- 源文件：`src/operator-page.html`（内联 CSS/JS/SVG，无外链字体/脚本/图片），构建产物 `src/operator-page.js`（`export const ADMIN_HTML`）。
- 设计参考（仅取思路，未照抄）：
  - [Modern SaaS Dashboard — Dribbble](https://dribbble.com/shots/27232558-Modern-SaaS-Dashboard-with-Next-js-Shadcn)：结构化左侧导航、KPI 卡片、大量留白与轻微阴影的「Premium」质感。
  - [Admin Dashboard — Dribbble](https://dribbble.com/shots/26006547-Admin-Dashboard)：分组侧栏导航、顶部指标卡 + 最近记录列表的信息层级。
  - [Aurum — gold/graphite Filament 主题](https://laraplugins.io/plugins/thalysjuvenal/aurum-filament-theme)：浅色内容区配常暗侧栏、金色点缀、表格数字等宽排版。
  - [Quant Revenue Intelligence Dashboard — Envato](https://elements.envato.com/quant-revenue-intelligence-and-sales-dashboard-XYZUAJG)：浅色工作区 + 深色导航 + 金色强调的高对比配色。
- 落地：TailDesk 品牌白/暖白底 + 金 `#efb348` + 深咖文字；深咖侧栏配金色高亮导航胶囊；圆角 20–26px 卡片；数字等宽；登录页左右分栏（暗色品牌面板 + 白色表单）；内联 SVG 图标；移动端（≤1024px 侧栏抽屉、≤760px 表格自动变卡片、≤520px 发布卡单列）。
- 功能页：登录（密码 + 6 位动态码、锁定倒计时、错误抖动）、概览（4 个统计卡 + 设备平台分布条 + 最近登录 + 最新版本）、用户（搜索/分页/详情抽屉/禁用/启用/重置密码/重置 TOTP/软删 + 二次确认/临时密码一次性弹窗）、设备（搜索/平台标签/在线状态/解绑确认）、短 ID（分组展示/复制短 ID 与地址/解绑确认）、审计日志（动作分类筛选/分页/详情可读化）、版本发布（四平台下载卡）、账户安全（改密表单 + 强度条 + 会话策略）。Toast、骨架屏、空状态、错误重试齐全。
- 已用本机 Edge 无头模式（CDP）真实登录并逐页截图核对（1440×1000 桌面 + 390×844 移动）：7 个页面 + 用户详情抽屉 + 审计筛选 + 移动端侧栏均正常，JS 运行时错误 0，移动端各页横向溢出 0 px；临时浏览器配置与自动化脚本已清理。
