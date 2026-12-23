# TailDesk Cloud API 契约 v0.1.0

远程桌面客户端的最小云端元数据后端。**只存元数据**：账号（含 TOTP 双因素配置）、地址簿、设备列表（含 `last_seen`）。
不参与连接建立，不做信令、不做中继、不做审计。技术栈：Cloudflare Workers（ES modules，纯 JS）+ D1（绑定名 `DB`）+ WebCrypto，无第三方运行时依赖。TOTP 算法为纯 JS 自实现（RFC 6238 / RFC 4226，HMAC-SHA1）。

- **Base URL**：Worker 地址，客户端可配置。本地默认 `http://127.0.0.1:8787`，线上形如 `https://taildesk-cloud.<你的子域>.workers.dev`。
- **数据格式**：请求与响应均为 JSON（`Content-Type: application/json; charset=utf-8`，响应附 `Cache-Control: no-store`）。
- **时间单位**：所有 `expires_at`、`updated_at`、`last_seen` 均为 Unix 毫秒时间戳。
- **错误格式**：HTTP 4xx/5xx + `{"error":"..."}`。
- **路径**：末尾多余的 `/` 会被忽略（`/api/me/` 等同 `/api/me`）；其余未知路径返回 404。

## 1. CORS

| 响应头 | 值 |
| --- | --- |
| `Access-Control-Allow-Origin` | 回显请求的 `Origin`（**不使用 `*`**）；请求没有 `Origin` 头时不下发该头 |
| `Access-Control-Allow-Headers` | `authorization, content-type` |
| `Access-Control-Allow-Methods` | `GET, POST, DELETE, OPTIONS` |
| `Vary` | `Origin` |

- 任意路径的 `OPTIONS` 预检直接返回 `204` + 空 body + 上述 CORS 头（不要求路径已注册）。
- 正常响应与错误响应（400/401/404/405/409/413/500/503）都带同样的 CORS 头。
- 不使用 Cookie、不带 `Access-Control-Allow-Credentials`；鉴权只走 `Authorization` 头。

## 2. 鉴权

需要鉴权的接口在请求头携带：

```
Authorization: Bearer <token>
```

- `token` 来自 `POST /api/login`，32 字节随机数的 base64url 编码（43 个字符）。
- 服务端只存 `SHA-256(token)` 的小写十六进制（`td_sessions.token_hash`），明文 token 不落库。
- 会话有效期 30 天；过期（`expires_at <= now`）、已登出、不存在或格式不对 → `401 {"error":"unauthorized"}`。
- 每次登录签发一个新 token，同一账号可同时存在多个有效会话；登出只删当前 token 的那条会话。
- 没有刷新 token、没有 Cookie、没有验证码/限流；token 请按密码同等对待，客户端用 HTTPS。

## 3. 通用请求体限制

- 请求体上限 **16 KB**：读 body 前先检查 `Content-Length`，超过直接 `413 {"error":"request body too large"}`；分块传输没有该头时读完再按 UTF-8 字节数兜底。
- 需要 JSON body 的接口：body 为空按 `{}` 处理；JSON 解析失败或顶层不是对象（`null`、数组、字符串、数字）→ `400 {"error":"invalid JSON body"}`。

## 4. 接口一览

| # | 方法 | 路径 | 鉴权 | 成功响应 |
| --- | --- | --- | --- | --- |
| 1 | POST | `/api/register` | 否 | `{ok:true}` |
| 2 | POST | `/api/login` | 否 | `{token, username, expires_at}` |
| 3 | POST | `/api/logout` | 是 | `{ok:true}` |
| 4 | GET | `/api/me` | 是 | `{username, totp_enabled}` |
| 5 | GET | `/api/totp/setup` | 是 | `{secret, uri}` |
| 6 | POST | `/api/totp/enable` | 是 | `{ok:true}` |
| 7 | POST | `/api/totp/disable` | 是 | `{ok:true}` |
| 8 | GET | `/api/addressbook` | 是 | `{items:[...]}` |
| 9 | POST | `/api/addressbook` | 是 | `{ok:true}` |
| 10 | DELETE | `/api/addressbook?device_id=xxx` | 是 | `{ok:true}` |
| 11 | POST | `/api/devices` | 是 | `{ok:true}` |
| 12 | GET | `/api/devices` | 是 | `{items:[...]}` |
| 13 | GET | `/api/health` | 否 | `{ok:true, service:"taildesk-cloud", version:"0.1.0"}` |

已注册路径用了未注册的方法（如 `PUT /api/me`）→ `405 {"error":"method not allowed"}`，响应带 `Allow` 头；未知路径 → `404 {"error":"not found"}`。需要鉴权的接口先鉴权再读 body：没带有效 token 一律 401（不会先报 400/413）。

## 5. 账号

### 字段规则

| 字段 | 规则 |
| --- | --- |
| `username` | 字符串，3–32 位，仅 `[A-Za-z0-9_.-]`；区分大小写，不 trim、不转小写 |
| `password` | 字符串，至少 8 位（按 UTF-16 长度计）；不 trim；总长受 16 KB body 限制 |
| `device_id` | 字符串，1–256 字符（不 trim、不限制字符集）；地址簿与设备表口径一致 |

### 1. `POST /api/register`

请求：`{"username":"alice","password":"correct horse battery"}`

- `200 {"ok":true}`：注册成功（不自动登录，需要再调 `/api/login`）。
- `400 {"error":"invalid username"}` / `400 {"error":"invalid password"}`：参数不合法。
- `409 {"error":"username exists"}`：用户名已存在（并发注册同名也由主键冲突兜底成 409）。

存储：`PBKDF2-SHA256`，**100000 次迭代**（Workers WebCrypto 硬上限，超过会直接抛错），16 字节随机盐；`salt` 与 32 字节派生结果都以 base64 存库，`algo` 固定写 `pbkdf2-sha256`。TOTP 状态存在同一张表的 `totp_secret`（base32，缺省空串）与 `totp_enabled`（0/1，缺省 0）。「用户名枚举」只在注册接口体现为重名 409，登录接口不区分账号不存在与密码错误。

### 2. `POST /api/login`

请求：`{"username":"alice","password":"correct horse battery","totp":"123456"}`（`totp` 可选，仅账号启用 TOTP 时需要）

- `200 {"token":"<43 位 base64url>","username":"alice","expires_at":1790000000000}`
  `expires_at = 登录时刻 + 30 天`（毫秒）。
- `401 {"error":"invalid username or password"}`：账号不存在、密码错误、缺字段或字段不是字符串。**不泄露账号是否存在，也不泄露是否启用了 TOTP。**
- 密码正确但账号已启用 TOTP 时：
  - 未传 `totp`（缺失 / `null` / 空串）→ `401 {"error":"totp required","totp_required":true}`
  - `totp` 不是 6 位数字字符串或不匹配（含前后各 1 个步长窗口）→ `401 {"error":"invalid totp code","totp_required":true}`
  - 匹配 → 正常返回 `{token, username, expires_at}`
- `400 {"error":"invalid JSON body"}`：body 不是合法 JSON 对象。

密码校验先于 TOTP 校验：密码错时始终只返回 `invalid username or password`，不会返回 `totp_required`。每次登录都会新插一条 `td_sessions`；库里只存 `sha256(token)`。过期的 session 行不会主动清理（表中可能残留，鉴权时按 `expires_at` 判无效）。

### 3. `POST /api/logout`（需鉴权）

- `200 {"ok":true}`：删除当前请求所用 token 对应的 session 行；无 body。
- `401 {"error":"unauthorized"}`：token 无效或已过期。

### 4. `GET /api/me`（需鉴权）

- `200 {"username":"alice","totp_enabled":false}`：`totp_enabled` 为布尔值，反映 `td_accounts.totp_enabled` 是否为 1。
- `401 {"error":"unauthorized"}`

## 6. TOTP 双因素认证

算法：RFC 6238 / RFC 4226，HMAC-SHA1，6 位数字，30 秒步长；验证时允许前后各 1 个步长（±30 秒）。secret 为 20 字节随机数，base32 编码（大写、无 padding，32 个字符）；base32 解码、HMAC-SHA1（WebCrypto `crypto.subtle.importKey('raw', ..., {name:'HMAC', hash:'SHA-1'})`）与动态截断均为纯 JS 自实现，无第三方依赖；code 必须是 6 位数字字符串，比较用常量时间循环。secret 明文存于 `td_accounts.totp_secret`。

otpauth URI 格式：

```
otpauth://totp/TailDesk:<URL 编码的 username>?secret=<BASE32>&issuer=TailDesk&algorithm=SHA1&digits=6&period=30
```

以下三个接口全部需要 `Authorization: Bearer <token>`；未带有效 token → `401 {"error":"unauthorized"}`（响应仍带 CORS 头）。

### 5. `GET /api/totp/setup`（需鉴权）

- 已启用 TOTP（`totp_enabled = 1`）→ `409 {"error":"totp already enabled"}`。
- 未启用 → 生成新 secret 存入 `td_accounts.totp_secret`，`totp_enabled` 保持 0（待确认），返回：
  `200 {"secret":"<32 位 base32>","uri":"otpauth://totp/TailDesk:alice?secret=...&issuer=TailDesk&algorithm=SHA1&digits=6&period=30"}`
- 可重复调用：每次重新生成 secret 并覆盖旧值（方便用户刷新二维码），未 enable 前不生效；`totp_secret` 为空时 enable 会报 `totp not set up`。

### 6. `POST /api/totp/enable`（需鉴权）

请求：`{"code":"123456"}`

- 未 setup（`totp_secret` 为空）→ `400 {"error":"totp not set up"}`。
- `code` 不是 6 位数字字符串或不匹配 → `400 {"error":"invalid totp code"}`。
- 匹配 → `totp_enabled = 1`，`200 {"ok":true}`。
- 403/409 之外没有额外限制：已启用时再次 enable（带正确 code）仍返回 200 `{ok:true}`。

### 7. `POST /api/totp/disable`（需鉴权）

请求：`{"code":"123456"}`

- 未启用（`totp_enabled != 1`）→ `400 {"error":"totp not enabled"}`。
- `code` 不匹配 → `400 {"error":"invalid totp code"}`。
- 匹配 → 清空 `totp_secret` 并将 `totp_enabled = 0`，`200 {"ok":true}`；之后登录不再需要 `totp`。

## 7. 地址簿

每个账号独立；主键 `(username, device_id)`。条目只存客户端给的元数据，服务端不做内容校验（`server` 可以是任意字符串，不要求协议前缀）。

### 8. `GET /api/addressbook`（需鉴权）

- `200 {"items":[{"device_id":"dev-a","name":"Office","server":"office.example:21118","perms":31,"updated_at":1790000000000}]}`
- 排序：`updated_at` 倒序；同一毫秒时 `device_id` 升序（稳定顺序）。
- 没有记录时 `items` 为 `[]`。字段永远齐全，`name`/`server` 缺省为 `""`，`perms` 缺省为 `0`。

### 9. `POST /api/addressbook`（需鉴权）

请求：`{"device_id":"dev-a","name":"Office","server":"office.example:21118","perms":31}`

- 必填：`device_id`（字符串，1–256 字符），缺失/类型不对/长度不对 → `400 {"error":"invalid device_id"}`。
- 可选：`name`、`server`（字符串，非字符串 → 400 `invalid name` / `invalid server`）；`perms`（数字，非有限数字 → 400 `invalid perms`；小数截断为整数）。
- `updated_at` 由服务端取当前毫秒，不接受客户端传入。
- **合并语义（upsert）**：同一 `username + device_id` 已存在时，**本次没传（缺省或 `null`）的可选字段保留旧值**；传了就更新（显式传空串 `""` / `0` 会清空该字段）。新条目缺省字段按 `""` / `0` 落库。`updated_at` 每次 POST 都刷新。
- `200 {"ok":true}`（不返回条目本身，需要最新值请再 GET）。
- 其余 400 / 401 如上。

### 10. `DELETE /api/addressbook?device_id=xxx`（需鉴权）

- `device_id` 走查询参数（需 URL 编码），必填且 1–256 字符；缺失/为空/超长 → `400 {"error":"invalid device_id"}`。
- `200 {"ok":true}`：删除该账号下该条目；条目不存在也返回 200（幂等）。

## 8. 设备列表

每个账号独立；主键 `(username, device_id)`。只用于展示设备与最近活跃时间，**不参与连接建立**。

### 11. `POST /api/devices`（需鉴权）

请求：`{"device_id":"dev-a","name":"PC-1","platform":"windows"}`

- 必填：`device_id`（字符串，1–256 字符），不合法 → `400 {"error":"invalid device_id"}`。
- 可选：`name`、`platform`（字符串，缺省或 `null` 按 `""`；非字符串 → 400 `invalid name` / `invalid platform`）。
- 新设备：插入一行，`last_seen = 当前毫秒`。
- 已有设备：**只有距上次写入超过 60 秒（`now - last_seen > 60000`）才更新** `last_seen`、`name`、`platform`；60 秒内的重复心跳不写数据库（节省 D1 写入额度），仍返回 `200 {"ok":true}`。
  - 推论：`last_seen` 最多可能滞后约 60 秒；60 秒内提交的 `name`/`platform` 变更会被忽略，直到下一次真正写入（>60 秒后）才一起落库。
  - 实现：一条 `INSERT ... ON CONFLICT(username, device_id) DO UPDATE ... WHERE excluded.last_seen - td_devices.last_seen > 60000`，条件不成立时 SQLite 不更新任何行。
- `200 {"ok":true}`。

### 12. `GET /api/devices`（需鉴权）

- `200 {"items":[{"device_id":"dev-a","name":"PC-1","platform":"windows","last_seen":1790000000000}]}`
- 排序：`last_seen` 倒序；同一毫秒时 `device_id` 升序。
- 没有设备时 `items` 为 `[]`。

## 9. 健康检查

### 13. `GET /api/health`（无需鉴权）

- `200 {"ok":true,"service":"taildesk-cloud","version":"0.1.0"}`。
- 不访问数据库；即使未绑定 `DB` 也返回 200。

## 10. 错误码汇总

| 状态码 | `error` | 触发场景 |
| --- | --- | --- |
| 400 | `invalid JSON body` | body 非 JSON 或顶层不是对象 |
| 400 | `invalid username` / `invalid password` | 注册参数不合法 |
| 400 | `invalid device_id` | 地址簿/设备接口的 `device_id` 缺失或不是 1–256 字符串 |
| 400 | `invalid name` / `invalid server` / `invalid platform` / `invalid perms` | 可选字段类型不对 |
| 400 | `totp not set up` | enable 时账号还没调用过 `/api/totp/setup` |
| 400 | `totp not enabled` | disable 时账号未启用 TOTP |
| 400 | `invalid totp code` | setup 后 enable / disable 的 code 不对 |
| 401 | `invalid username or password` | 登录失败（统一文案；密码错时不会暴露 TOTP 状态） |
| 401 | `totp required` | 密码正确、账号已启用 TOTP，但登录未传 `totp`（附 `totp_required:true`） |
| 401 | `invalid totp code` | 密码正确、账号已启用 TOTP，但登录的 `totp` 不匹配（附 `totp_required:true`） |
| 401 | `unauthorized` | 需要鉴权的接口没带有效 token |
| 404 | `not found` | 路径未注册 |
| 405 | `method not allowed` | 路径已注册但方法不对（带 `Allow` 头） |
| 409 | `username exists` | 注册重名 |
| 409 | `totp already enabled` | 已启用 TOTP 时再次调用 `/api/totp/setup` |
| 413 | `request body too large` | 请求体超过 16 KB |
| 500 | `internal error` | 未预期的内部错误（细节只写 Worker 日志） |
| 503 | `database not configured` | Worker 没有绑定 `DB`（健康检查除外） |

## 11. 数据库

表结构见 [`schema.sql`](./schema.sql)，表名统一 `td_` 前缀：`td_accounts`、`td_sessions`、`td_addressbook`、`td_devices`。所有时间戳列为 `INTEGER`（毫秒）。`td_accounts` 含 `totp_secret TEXT NOT NULL DEFAULT ''`、`totp_enabled INTEGER NOT NULL DEFAULT 0`（已有库的迁移 SQL 见 README）。没有审计表，也不记录连接/信令数据。

## 12. curl 示例

以下示例在 bash / Git Bash / WSL 中可直接运行；`TOKEN` 换成登录返回的 token。线上把 `BASE` 换成自己的 Worker 地址即可。

```bash
BASE=http://127.0.0.1:8787

# 健康检查
curl -s "$BASE/api/health"

# 注册（重名会得到 409 {"error":"username exists"}）
curl -s -X POST "$BASE/api/register" \
  -H 'Content-Type: application/json' \
  -d '{"username":"alice","password":"correct horse battery"}'

# 登录：响应里的 token 是后面所有接口的 Bearer
curl -s -X POST "$BASE/api/login" \
  -H 'Content-Type: application/json' \
  -d '{"username":"alice","password":"correct horse battery"}'
# => {"token":"...","username":"alice","expires_at":...}

TOKEN='<把登录返回的 token 填这里>'

# 当前用户（totp_enabled 为 true/false）
curl -s "$BASE/api/me" -H "Authorization: Bearer $TOKEN"

# TOTP 设置：拿到 secret / otpauth URI，用验证器 App 扫码或手动录入
curl -s "$BASE/api/totp/setup" -H "Authorization: Bearer $TOKEN"
# => {"secret":"...","uri":"otpauth://totp/TailDesk:alice?secret=...&issuer=TailDesk&algorithm=SHA1&digits=6&period=30"}

# 启用 TOTP（code 为验证器当前 6 位数字）
curl -s -X POST "$BASE/api/totp/enable" \
  -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
  -d '{"code":"123456"}'
# => {"ok":true}

# 启用后登录必须带 totp
curl -s -X POST "$BASE/api/login" \
  -H 'Content-Type: application/json' \
  -d '{"username":"alice","password":"correct horse battery","totp":"123456"}'

# 关闭 TOTP（需当前 code；成功后清空 secret）
curl -s -X POST "$BASE/api/totp/disable" \
  -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
  -d '{"code":"123456"}'

# 写地址簿（device_id 必填；可选字段省略则保留旧值，传空串/0 则清空）
curl -s -X POST "$BASE/api/addressbook" \
  -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
  -d '{"device_id":"dev-a","name":"Office","server":"office.example:21118","perms":31}'

# 读地址簿（updated_at 倒序）
curl -s "$BASE/api/addressbook" -H "Authorization: Bearer $TOKEN"

# 删地址簿（device_id 放查询参数并 URL 编码）
curl -s -X DELETE "$BASE/api/addressbook?device_id=dev-a" \
  -H "Authorization: Bearer $TOKEN"

# 设备心跳（60 秒内的重复调用不会写库）
curl -s -X POST "$BASE/api/devices" \
  -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
  -d '{"device_id":"dev-a","name":"PC-1","platform":"windows"}'

# 设备列表（last_seen 倒序）
curl -s "$BASE/api/devices" -H "Authorization: Bearer $TOKEN"

# 登出（只注销当前 token）
curl -s -X POST "$BASE/api/logout" -H "Authorization: Bearer $TOKEN"

# CORS 预检：应返回 204，且 Access-Control-Allow-Origin 回显 Origin
curl -s -i -X OPTIONS "$BASE/api/login" \
  -H 'Origin: https://client.example' \
  -H 'Access-Control-Request-Method: POST'
```

没有 `curl` 的 Windows 环境可以用 PowerShell：

```powershell
$BASE = 'http://127.0.0.1:8787'
Invoke-RestMethod -Method Post -Uri "$BASE/api/login" -ContentType 'application/json' `
  -Body '{"username":"alice","password":"correct horse battery"}'
$TOKEN = '<token>'
Invoke-RestMethod -Uri "$BASE/api/me" -Headers @{ Authorization = "Bearer $TOKEN" }
Invoke-RestMethod -Uri "$BASE/api/addressbook" -Headers @{ Authorization = "Bearer $TOKEN" }
```

## 13. 非目标 / 已知边界

- 不做：WebRTC 信令、TURN/中继、连接审计、图形验证码、登录限流、token 刷新、账号删除/改密。
- TOTP 已知边界：`totp_secret` 明文存库（D1 权限即等同 2FA 凭据，请勿导出/公开库内容）；没有恢复码/备用码；同一 30 秒窗口内没有 code 防重放；TOTP 校验失败没有次数限制/锁定（登录接口整体也无登录限流）；未启用 TOTP 的现有会话不会被强制失效，启用/停用只影响后续登录。
- 没有后台定时任务清理过期 session；`td_sessions` 会缓慢增长，需要时手动 `DELETE FROM td_sessions WHERE expires_at <= <now>`。
- 设备心跳的 60 秒节流是「省写入」而不是「实时在线状态」；客户端不要把 `last_seen` 当作精确到秒的心跳。
- `device_id` 不做字符集限制（契约只要求 1–256 字符），客户端自己注意规范化。
