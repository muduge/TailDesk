# TailDesk Cloud（Cloudflare Workers + D1）

远程桌面客户端 TailDesk 的最小云端元数据后端：**账号、地址簿、设备列表（带 `last_seen`）**。

- 不参与连接建立：不做信令、不做 TURN/中继、不做审计、不存连接内容。
- Cloudflare Workers ES modules（纯 JS，不需要 TypeScript 编译）+ D1（绑定名 `DB`）+ WebCrypto。
- 不用 Durable Objects / KV / R2；没有第三方运行时依赖，`package.json` 只有 `wrangler` 一个 devDependency。
- 接口契约见 [`CONTRACT.md`](./CONTRACT.md)，表结构见 [`schema.sql`](./schema.sql)。

## 目录

```
cf-worker/
├── package.json          # name=taildesk-cloud，scripts: dev / deploy / db:local / db:remote / test
├── wrangler.jsonc        # Worker 配置：main=src/index.js，D1 绑定 DB → taildesk-db
├── schema.sql            # td_accounts / td_sessions / td_addressbook / td_devices
├── src/
│   ├── index.js          # 路由 + CORS + 统一错误处理
│   ├── auth.js           # 注册/登录/登出/me + TOTP 路由 + PBKDF2/token/鉴权辅助 + 共用 HTTP 小工具
│   ├── totp.js           # TOTP 纯函数：base32、HMAC-SHA1 动态截断、±1 步长校验、otpauth URI
│   ├── addressbook.js    # 地址簿 CRUD
│   └── devices.js        # 设备心跳（60 秒写入节流）+ 列表
├── test/
│   └── local-smoke.mjs   # 本地冒烟测试（node:sqlite 模拟 D1，零依赖、不联网）
├── CONTRACT.md           # API 契约 + curl 示例
└── README.md
```

## 前置条件

- Node.js 20 或更新（wrangler 4 的要求；本机用 Node 24 验证过）。
- 一个 Cloudflare 账号（免费版即可），并已启用 `*.workers.dev` 子域（或在步骤 5 后绑定自定义域）。
- 首次部署需要联网。

## 首次部署（按顺序）

在 `cf-worker` 目录下执行（PowerShell / cmd 都一样）：

```powershell
cd D:\taildesk\cloud\cf-worker

# 1. 安装 wrangler（只装 devDependencies，唯一依赖是 wrangler）
npm install

# 2. 登录 Cloudflare（会打开浏览器授权；无浏览器的 CI 用 CLOUDFLARE_API_TOKEN 环境变量）
npx wrangler login

# 3. 创建 D1 数据库，记下输出里的 database_id
npx wrangler d1 create taildesk-db
```

`d1 create` 会输出类似：

```
✅ Successfully created DB 'taildesk-db'
database_id = "12345678-90ab-cdef-1234-567890abcdef"
```

```powershell
# 4. 编辑 wrangler.jsonc，把 d1_databases[0].database_id 的
#    "REPLACE_WITH_DATABASE_ID" 换成上面得到的 UUID
#    （binding 保持 "DB"，database_name 保持 "taildesk-db"）

# 5. 在远程库建表（可重复执行，全部 IF NOT EXISTS）
npm run db:remote
#   等价于：npx wrangler d1 execute taildesk-db --remote --file=./schema.sql

# 确认 4 张表都在
npx wrangler d1 execute taildesk-db --remote --command "SELECT name FROM sqlite_master WHERE type='table' ORDER BY name"
# 应看到 td_accounts / td_addressbook / td_devices / td_sessions

# 6. 部署
npm run deploy
#   等价于：npx wrangler deploy
```

部署成功后会打印 Worker 地址，形如：

```
https://taildesk-cloud.<你的子域>.workers.dev
```

把这个地址填进客户端（或客户端设置里的「云端基址」）。**不要部署前忘了替换 `database_id`**，占位符状态下 `wrangler deploy` 会失败。

线上验证：

```powershell
Invoke-RestMethod https://taildesk-cloud.<你的子域>.workers.dev/api/health
# ok  service        version
# --  -------------  -------
# True taildesk-cloud 0.1.0
```

完整接口自测见 [`CONTRACT.md`](./CONTRACT.md) 第 12 节的 curl 示例（注册 → 登录 → TOTP → 写地址簿 → 心跳 → 列表 → 登出）。

## 已有库迁移：给 `td_accounts` 加 TOTP 两列

`schema.sql` 里的 `CREATE TABLE IF NOT EXISTS` 不会给**已存在**的 `td_accounts` 补列，所以已有库（远程或本地 D1）必须手动执行两条 `ALTER TABLE`（只执行一次；重复执行会报 `duplicate column name`，可忽略）：

```sql
ALTER TABLE td_accounts ADD COLUMN totp_secret TEXT NOT NULL DEFAULT '';
ALTER TABLE td_accounts ADD COLUMN totp_enabled INTEGER NOT NULL DEFAULT 0;
```

用 wrangler 执行：

```powershell
cd D:\taildesk\cloud\cf-worker

# 远程库（线上）
npx wrangler d1 execute taildesk-db --remote --command "ALTER TABLE td_accounts ADD COLUMN totp_secret TEXT NOT NULL DEFAULT ''"
npx wrangler d1 execute taildesk-db --remote --command "ALTER TABLE td_accounts ADD COLUMN totp_enabled INTEGER NOT NULL DEFAULT 0"

# 本地库（wrangler dev 用的 .wrangler/state）
npx wrangler d1 execute taildesk-db --local --command "ALTER TABLE td_accounts ADD COLUMN totp_secret TEXT NOT NULL DEFAULT ''"
npx wrangler d1 execute taildesk-db --local --command "ALTER TABLE td_accounts ADD COLUMN totp_enabled INTEGER NOT NULL DEFAULT 0"
```

新建库直接用 `schema.sql`（已包含这两列），不需要 ALTER。验证列已存在：

```powershell
npx wrangler d1 execute taildesk-db --remote --command "PRAGMA table_info(td_accounts)"
# 输出里应有 totp_secret、totp_enabled 两行
```

旧的已有账号迁移后 `totp_secret=''`、`totp_enabled=0`，登录行为不变（不需要 `totp`），直到用户主动调用 `/api/totp/setup` + `/api/totp/enable`。

## TOTP 双因素说明

- 算法：RFC 6238 / RFC 4226，HMAC-SHA1，6 位数字，30 秒步长，验证允许前后各 1 个步长（±30s）。secret 为 20 字节随机数，base32 编码（大写、无 padding）。纯 JS + WebCrypto 自实现，无第三方依赖，见 `src/totp.js`。
- 接口：`GET /api/totp/setup`（生成/刷新 secret 与 otpauth URI，不启用）、`POST /api/totp/enable {code}`、`POST /api/totp/disable {code}`，全部需要 Bearer token；`POST /api/login` 在账号启用后必须带 `totp`；`GET /api/me` 增加 `totp_enabled` 布尔字段。细节见 [`CONTRACT.md`](./CONTRACT.md) 第 6 节。
- 首次启用流程：登录 → `GET /api/totp/setup` 拿 `secret` / `uri`（用 Google Authenticator、Microsoft Authenticator、2FAS 等扫码或手输 secret）→ 用验证器当前 6 位 code 调 `POST /api/totp/enable` → 之后登录必须带 `totp`。setup 可重复调用，每次覆盖旧 secret（未 enable 前旧二维码不生效）。
- 安全边界：`totp_secret` 明文存放在 D1（不要导出/公开库内容）；没有备用恢复码、没有 TOTP 失败次数限制/锁定；同一 30 秒窗口内没有 code 防重放。忘记验证器只能改库清空 `totp_secret` 并把 `totp_enabled` 置 0（或带正确 code 调 disable）。

## 本地开发（`wrangler dev`）

不需要真的部署，也不用动远程库：

```powershell
cd D:\taildesk\cloud\cf-worker
npm install

# 在本地 D1（.wrangler/state 下）建表
npm run db:local
# 等价于：npx wrangler d1 execute taildesk-db --local --file=./schema.sql

# 启动本地 Worker
npm run dev
# 等价于：npx wrangler dev，默认监听 http://127.0.0.1:8787
```

另开一个终端测试：

```powershell
$BASE = 'http://127.0.0.1:8787'
Invoke-RestMethod "$BASE/api/health"
$r = Invoke-RestMethod -Method Post -Uri "$BASE/api/login" -ContentType 'application/json' `
  -Body '{"username":"alice","password":"correct horse battery"}'
$TOKEN = $r.token
Invoke-RestMethod -Uri "$BASE/api/me" -Headers @{ Authorization = "Bearer $TOKEN" }
```

说明：

- `wrangler dev` 默认就是本地模式，读写的是本地 D1，不会碰线上库；本地数据目录是 `.wrangler/state`。
- 想从零重来可以停掉 dev 后删除 `.wrangler/state`（只删这个本地状态目录），再跑 `npm run db:local`。
- 如果本地启动时提示找不到 `DB` 绑定，检查 `wrangler.jsonc` 的 `d1_databases` 段是否完整；`database_id` 先用占位符也能跑本地 dev。

## 本地冒烟测试（不联网、不需要 wrangler）

```powershell
npm test
# 等价于：node test/local-smoke.mjs   （本机 Node 在 D:\nodejs\node.exe）
```

> 这个测试依赖 Node 自带的 `node:sqlite`，需要 Node 22.5+（在 Node 24 上实测通过，无需 `--experimental-sqlite`）。只用 `wrangler dev` / 部署的话 Node 20+ 即可；若你的 Node 跑不了 `npm test`，可以跳过它，直接用 `wrangler dev` + curl 验证。

`test/local-smoke.mjs` 用 Node 自带的 `node:sqlite` 在内存里模拟 D1，把 `src/index.js` 的 `fetch` 当普通函数调用，按 `CONTRACT.md` 校验 201 项：CORS 预检、注册/重名/参数校验、登录与 token 落库形式（只存 SHA-256）、`/api/me`、TOTP setup 覆盖旧 secret / enable / disable / 登录 totp 校验 / 409 与 401 分支、地址簿倒序、合并语义（省略字段保留旧值）与显式清空、删除幂等、账号隔离、设备心跳 60 秒内不写库 / 超过 60 秒才写、16KB 请求体 413、会话过期与登出失效、未绑定 DB 时 503 等。测试不需要网络、不会创建任何文件。

TOTP 算法在测试里独立校验（不是「生成后自己校验自己」）：测试侧用 Node `crypto` 的 HMAC-SHA1 独立实现计算 code，并用 RFC 固定向量（secret `GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ`，t=59s → `287082`）同时验证 `src/totp.js` 的 `verifyTotp` 和 worker 的 enable/login/disable 全流程，以及 ±1 步长窗口边界。

语法检查：

```powershell
D:\nodejs\node.exe --check src\index.js
D:\nodejs\node.exe --check src\auth.js
D:\nodejs\node.exe --check src\totp.js
D:\nodejs\node.exe --check src\addressbook.js
D:\nodejs\node.exe --check src\devices.js
D:\nodejs\node.exe --check test\local-smoke.mjs
```

## 运维备注

- **D1 写入额度**：免费版 D1 约 10 万行写入/天（以 Cloudflare 当前套餐说明为准）。设备心跳在距上次写入 60 秒内不会更新 `last_seen`，所以一台设备一天最多约 1440 次写入；地址簿只在用户主动保存时写。
- **会话清理**：过期 session 不会自动删，需要时手动执行：
  `npx wrangler d1 execute taildesk-db --remote --command "DELETE FROM td_sessions WHERE expires_at <= 1790000000000"`（时间戳换成当前毫秒）。
- **CORS**：`Access-Control-Allow-Origin` 回显请求的 `Origin`，不使用 `*`。如果在 Worker 前面再套反向代理/CDN，注意保留 `Origin` 请求头。
- **安全**：密码用 PBKDF2-SHA256 100000 次 + 16 字节随机盐，token 只存 SHA-256；TOTP 用独立 20 字节随机 secret、HMAC-SHA1 6 位数字（±30s 窗口），`totp_secret` 明文存 D1；客户端到 Worker 必须走 HTTPS（`workers.dev` 默认 HTTPS）。这个最小实现没有登录限流/验证码，TOTP 也无失败次数限制和恢复码。
- **删除资源**（谨慎，不可恢复）：`npx wrangler delete` 删 Worker；`npx wrangler d1 delete taildesk-db` 删数据库。
- `.gitignore` 已排除 `node_modules/`、`.wrangler/`、`.dev.vars`；不要把任何密钥提交进仓库。

## 改代码后

改 `src/*.js` 或 `schema.sql` → 本地 `npm test` + `npm run dev` 自测 → `npm run deploy`。如果改了表结构，先 `schema.sql` 里加 `CREATE TABLE IF NOT EXISTS` 或迁移语句，再对远程库执行 `wrangler d1 execute`。
