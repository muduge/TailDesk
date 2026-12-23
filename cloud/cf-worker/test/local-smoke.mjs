// 本地冒烟测试：不装任何依赖、不联网、不部署。
//
// 用 Node 24 自带的 node:sqlite 在内存里建一套 D1 兼容层（prepare/bind/first/all/run），
// 把 src/index.js 的 fetch 当成普通函数调用，按 CONTRACT.md 逐条验证行为。
//
// 运行：D:\nodejs\node.exe test/local-smoke.mjs   （或 npm test）
// 说明：这是本地验证用的近似环境，不是真正的 Workers 运行时；部署后仍建议用 curl 复测。

import { DatabaseSync } from 'node:sqlite'
import { createHash, createHmac } from 'node:crypto'
import { readFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import worker from '../src/index.js'
import { verifyTotp } from '../src/totp.js'

const here = dirname(fileURLToPath(import.meta.url))
const schema = readFileSync(join(here, '..', 'schema.sql'), 'utf8')

// ---------------------------------------------------------------------------
// 极简 D1 兼容层（只实现 Worker 用到的那部分：prepare / bind / first / all / run）
// ---------------------------------------------------------------------------

class D1Statement {
  constructor(db, sql, params = []) {
    this.db = db
    this.sql = sql
    this.params = params
  }

  bind(...params) {
    return new D1Statement(this.db, this.sql, params)
  }

  async first() {
    const row = this.db.prepare(this.sql).get(...this.params)
    return row === undefined ? null : { ...row }
  }

  async all() {
    const results = this.db.prepare(this.sql).all(...this.params).map((row) => ({ ...row }))
    return { results, success: true, meta: { changes: 0 } }
  }

  async run() {
    const info = this.db.prepare(this.sql).run(...this.params)
    return {
      results: [],
      success: true,
      meta: { changes: Number(info.changes || 0), last_row_id: Number(info.lastInsertRowid || 0) },
    }
  }
}

function createD1() {
  const db = new DatabaseSync(':memory:')
  db.exec(schema)
  return {
    raw: db,
    prepare(sql) {
      return new D1Statement(db, sql)
    },
  }
}

const env = { DB: createD1() }

// ---------------------------------------------------------------------------
// 请求 / 断言小工具
// ---------------------------------------------------------------------------

let checks = 0
let failures = 0

function check(name, condition, detail = '') {
  checks++
  if (condition) {
    console.log(`PASS  ${name}`)
  } else {
    failures++
    console.log(`FAIL  ${name}${detail ? ` — ${detail}` : ''}`)
  }
}

function equal(name, actual, expected) {
  const ok = JSON.stringify(actual) === JSON.stringify(expected)
  check(name, ok, `actual=${JSON.stringify(actual)} expected=${JSON.stringify(expected)}`)
}

async function call(method, path, options = {}) {
  const headers = { ...(options.headers || {}) }
  if (options.origin !== undefined) headers.Origin = options.origin
  if (options.token) headers.Authorization = `Bearer ${options.token}`
  let body
  if (options.rawBody !== undefined) {
    body = options.rawBody
    if (!('content-type' in headers)) headers['content-type'] = 'application/json'
  } else if (options.body !== undefined) {
    body = JSON.stringify(options.body)
    headers['content-type'] = 'application/json'
  }
  const request = new Request(`http://localhost${path}`, { method, headers, body })
  const response = await worker.fetch(request, env, {})
  const text = await response.text()
  let json = null
  try {
    json = JSON.parse(text)
  } catch {
    json = null
  }
  return { status: response.status, headers: response.headers, json, text }
}

const sha256Hex = (text) => createHash('sha256').update(text).digest('hex')
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms))
const KEYS = (object) => Object.keys(object).sort()

// 测试侧独立的 TOTP 参考实现（Node crypto），不依赖被测试的 src/totp.js。
const B32 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567'
function b32DecodeNode(text) {
  let bits = 0
  let value = 0
  const out = []
  for (const ch of text.toUpperCase().replace(/=+$/, '')) {
    const idx = B32.indexOf(ch)
    if (idx === -1) throw new Error('invalid base32 char: ' + ch)
    value = (value << 5) | idx
    bits += 5
    if (bits >= 8) {
      out.push((value >>> (bits - 8)) & 0xff)
      bits -= 8
    }
  }
  return Buffer.from(out)
}
function nodeTotp(secretBase32, nowMs = Date.now()) {
  const counter = Math.floor(nowMs / 1000 / 30)
  const buf = Buffer.alloc(8)
  buf.writeBigUInt64BE(BigInt(counter))
  const mac = createHmac('sha1', b32DecodeNode(secretBase32)).update(buf).digest()
  const offset = mac[mac.length - 1] & 0x0f
  const binary =
    ((mac[offset] & 0x7f) << 24) | (mac[offset + 1] << 16) | (mac[offset + 2] << 8) | mac[offset + 3]
  return String(binary % 1_000_000).padStart(6, '0')
}

// ---------------------------------------------------------------------------
// 测试
// ---------------------------------------------------------------------------

// --- CORS / health ---------------------------------------------------------
{
  const origin = 'https://client.example'
  const pre = await call('OPTIONS', '/api/login', { origin })
  equal('OPTIONS 预检状态码 204', pre.status, 204)
  equal('预检回显 Origin', pre.headers.get('access-control-allow-origin'), origin)
  equal('预检 Allow-Headers', pre.headers.get('access-control-allow-headers'), 'authorization, content-type')
  equal('预检 Allow-Methods', pre.headers.get('access-control-allow-methods'), 'GET, POST, DELETE, OPTIONS')
  check('预检不是 *', pre.headers.get('access-control-allow-origin') !== '*')
  check('预检响应体为空', pre.text === '')

  const health = await call('GET', '/api/health')
  equal('health 200', health.status, 200)
  equal('health 响应体', health.json, { ok: true, service: 'taildesk-cloud', version: '0.1.0' })
  check('无 Origin 时不发 ACAO', health.headers.get('access-control-allow-origin') === null)
  check('health 是 application/json', /application\/json/.test(health.headers.get('content-type') || ''))

  const healthOrigin = await call('GET', '/api/health', { origin: 'tauri://localhost' })
  equal('health 回显 Origin', healthOrigin.headers.get('access-control-allow-origin'), 'tauri://localhost')
  equal('health 带尾斜杠也能路由', (await call('GET', '/api/health/')).status, 200)
}

// --- 未鉴权 / 404 / 405 ----------------------------------------------------
{
  const is4xx = await call('GET', '/api/me')
  equal('GET /api/me 无 token → 401', is4xx.status, 401)
  check('401 错误体是 {error}', typeof is4xx.json?.error === 'string')
  equal('GET /api/addressbook 无 token → 401', (await call('GET', '/api/addressbook')).status, 401)
  equal('GET /api/devices 无 token → 401', (await call('GET', '/api/devices')).status, 401)
  equal('POST /api/devices 无 token → 401', (await call('POST', '/api/devices', { body: { device_id: 'x' } })).status, 401)
  equal('POST /api/logout 无 token → 401', (await call('POST', '/api/logout')).status, 401)

  const notFound = await call('GET', '/api/nope', { origin: 'https://client.example' })
  equal('未知路径 404', notFound.status, 404)
  equal('404 错误体', notFound.json, { error: 'not found' })
  equal('404 也带 CORS 头', notFound.headers.get('access-control-allow-origin'), 'https://client.example')

  const wrongMethod = await call('PUT', '/api/me')
  equal('已存在路径用错方法 → 405', wrongMethod.status, 405)
  check('405 带 Allow 头', (wrongMethod.headers.get('allow') || '').includes('GET'))
}

// --- 注册 ------------------------------------------------------------------
{
  const origin = 'http://localhost:1420'
  equal('用户名过短 400', (await call('POST', '/api/register', { body: { username: 'ab', password: 'password1' } })).status, 400)
  equal('用户名含空格 400', (await call('POST', '/api/register', { body: { username: 'bad name', password: 'password1' } })).status, 400)
  equal('用户名含非法字符 400', (await call('POST', '/api/register', { body: { username: 'bad/name', password: 'password1' } })).status, 400)
  equal('用户名 33 位 400', (await call('POST', '/api/register', { body: { username: 'a'.repeat(33), password: 'password1' } })).status, 400)
  equal('密码 7 位 400', (await call('POST', '/api/register', { body: { username: 'alice', password: '1234567' } })).status, 400)
  equal('密码非字符串 400', (await call('POST', '/api/register', { body: { username: 'alice', password: 12345678 } })).status, 400)
  equal('非 JSON 请求体 400', (await call('POST', '/api/register', { rawBody: '{not json' })).status, 400)
  equal('JSON 数组请求体 400', (await call('POST', '/api/register', { rawBody: '[]' })).status, 400)

  const ok = await call('POST', '/api/register', {
    origin,
    body: { username: 'alice', password: 'correct horse battery' },
  })
  equal('注册 alice 200', ok.status, 200)
  equal('注册返回 {ok:true}', ok.json, { ok: true })
  equal('注册响应也回显 Origin', ok.headers.get('access-control-allow-origin'), origin)

  const dup = await call('POST', '/api/register', { body: { username: 'alice', password: 'another password' } })
  equal('重名 409', dup.status, 409)
  equal('重名错误文案', dup.json, { error: 'username exists' })

  equal('用户名 3 位可注册', (await call('POST', '/api/register', { body: { username: 'bob', password: 'bob password' } })).status, 200)
  equal('用户名 32 位含 _.- 可注册', (await call('POST', '/api/register', { body: { username: 'A' + 'b_-9'.repeat(7) + 'z', password: 'password1' } })).status, 200)

  const account = await env.DB.prepare('SELECT username, salt, hash, algo, created_at FROM td_accounts WHERE username = ?').bind('alice').first()
  check('alice 账号已入库', account !== null)
  const saltBytes = Buffer.from(account.salt, 'base64')
  const hashBytes = Buffer.from(account.hash, 'base64')
  check('salt 是 base64 的 16 字节', saltBytes.length === 16, `len=${saltBytes.length}`)
  check('hash 是 base64 的 32 字节', hashBytes.length === 32, `len=${hashBytes.length}`)
  equal('algo 为 pbkdf2-sha256', account.algo, 'pbkdf2-sha256')
  check('落库的不是明文密码', !JSON.stringify(account).includes('correct horse battery'))
}

// --- 登录 ------------------------------------------------------------------
let aliceToken = ''
let aliceExpiresAt = 0
{
  const bad = await call('POST', '/api/login', { body: { username: 'alice', password: 'wrong password' } })
  equal('密码错误 401', bad.status, 401)
  check('401 不说明具体原因', JSON.stringify(bad.json) === JSON.stringify({ error: 'invalid username or password' }))
  equal('账号不存在 401', (await call('POST', '/api/login', { body: { username: 'nobody', password: 'whatever1' } })).status, 401)
  equal('缺字段 401', (await call('POST', '/api/login', { body: { username: 'alice' } })).status, 401)
  equal('登录非 JSON 400', (await call('POST', '/api/login', { rawBody: 'not-json' })).status, 400)

  const before = Date.now()
  const ok = await call('POST', '/api/login', { body: { username: 'alice', password: 'correct horse battery' } })
  const after = Date.now()
  equal('登录 alice 200', ok.status, 200)
  equal('登录响应字段', KEYS(ok.json || {}), ['expires_at', 'token', 'username'])
  equal('登录返回 username', ok.json.username, 'alice')
  check('token 是 43 位 base64url（32 字节）', /^[A-Za-z0-9_-]{43}$/.test(ok.json.token || ''), ok.json.token)
  check('expires_at 是毫秒时间戳且在 30 天后', ok.json.expires_at >= before + 30 * 86400000 && ok.json.expires_at <= after + 30 * 86400000, String(ok.json.expires_at))
  aliceToken = ok.json.token
  aliceExpiresAt = ok.json.expires_at

  check('库里没有明文 token', (await env.DB.prepare('SELECT COUNT(*) AS n FROM td_sessions WHERE token_hash = ?').bind(aliceToken).first()).n === 0)
  const session = await env.DB.prepare('SELECT token_hash, username, expires_at, created_at FROM td_sessions WHERE token_hash = ?').bind(sha256Hex(aliceToken)).first()
  check('库里存的是 SHA-256(token) 十六进制', session !== null && session.token_hash === sha256Hex(aliceToken) && /^[0-9a-f]{64}$/.test(session.token_hash))
  equal('session.username 正确', session?.username, 'alice')
  equal('session.expires_at 与响应一致', Number(session?.expires_at), aliceExpiresAt)

  const second = await call('POST', '/api/login', { body: { username: 'alice', password: 'correct horse battery' } })
  check('重复登录签发不同 token', second.json?.token && second.json.token !== aliceToken)
  // 把第二个 token 登出掉，保留第一个继续测
  await call('POST', '/api/logout', { token: second.json.token })
}

// --- me --------------------------------------------------------------------
let bobToken = ''
{
  const me = await call('GET', '/api/me', { token: aliceToken })
  equal('GET /api/me 200', me.status, 200)
  equal('GET /api/me 响应体', me.json, { username: 'alice', totp_enabled: false })
  equal('错误 token 401', (await call('GET', '/api/me', { token: 'not-a-real-token' })).status, 401)
  equal('空 Bearer 401', (await call('GET', '/api/me', { headers: { authorization: 'Bearer' } })).status, 401)
  equal('无 Bearer 前缀 401', (await call('GET', '/api/me', { headers: { authorization: aliceToken } })).status, 401)
  equal('小写 bearer 也接受', (await call('GET', '/api/me', { headers: { authorization: `bearer ${aliceToken}` } })).status, 200)

  const bob = await call('POST', '/api/login', { body: { username: 'bob', password: 'bob password' } })
  equal('bob 登录 200', bob.status, 200)
  bobToken = bob.json.token
}

// --- 地址簿 ----------------------------------------------------------------
{
  const empty = await call('GET', '/api/addressbook', { token: aliceToken })
  equal('地址簿初始为空', empty.json, { items: [] })

  equal('POST 缺 device_id 400', (await call('POST', '/api/addressbook', { token: aliceToken, body: { name: 'x' } })).status, 400)
  equal('POST 空 device_id 400', (await call('POST', '/api/addressbook', { token: aliceToken, body: { device_id: '' } })).status, 400)
  equal('POST 非字符串 device_id 400', (await call('POST', '/api/addressbook', { token: aliceToken, body: { device_id: 123 } })).status, 400)
  equal('POST 257 字符 device_id 400', (await call('POST', '/api/addressbook', { token: aliceToken, body: { device_id: 'd'.repeat(257) } })).status, 400)
  equal('POST 非法 perms 400', (await call('POST', '/api/addressbook', { token: aliceToken, body: { device_id: 'dev-a', perms: 'abc' } })).status, 400)
  equal('POST 非法 name 400', (await call('POST', '/api/addressbook', { token: aliceToken, body: { device_id: 'dev-a', name: 5 } })).status, 400)

  const one = await call('POST', '/api/addressbook', {
    token: aliceToken,
    body: { device_id: 'a', name: 'A', server: '192.168.1.10:21118', perms: 7 },
  })
  equal('POST 1 字符 device_id 200', one.status, 200)
  equal('POST 地址簿返回 {ok:true}', one.json, { ok: true })

  await sleep(5)
  equal('POST 256 字符 device_id 200', (await call('POST', '/api/addressbook', { token: aliceToken, body: { device_id: 'd'.repeat(256), name: 'Long' } })).status, 200)
  await sleep(5)
  equal('POST dev-a 200', (await call('POST', '/api/addressbook', { token: aliceToken, body: { device_id: 'dev-a', name: 'Office', server: 'office.example:21118', perms: 31 } })).status, 200)
  await sleep(5)
  equal('POST dev-b 200（仅 device_id）', (await call('POST', '/api/addressbook', { token: aliceToken, body: { device_id: 'dev-b' } })).status, 200)

  const list = await call('GET', '/api/addressbook', { token: aliceToken })
  equal('地址簿 4 条', list.json?.items?.length, 4)
  equal('地址簿按 updated_at 倒序', list.json.items.map((item) => item.device_id), ['dev-b', 'dev-a', 'd'.repeat(256), 'a'])
  equal('地址簿条目字段', KEYS(list.json.items[0]), ['device_id', 'name', 'perms', 'server', 'updated_at'])
  equal('addressbook 缺省字段为空串 / 0', list.json.items[0], { device_id: 'dev-b', name: '', server: '', perms: 0, updated_at: list.json.items[0].updated_at })
  check('updated_at 是毫秒时间戳', list.json.items.every((item) => Number.isInteger(item.updated_at) && item.updated_at > 1_600_000_000_000))
  equal('dev-a 字段写入正确', { name: list.json.items[1].name, server: list.json.items[1].server, perms: list.json.items[1].perms }, { name: 'Office', server: 'office.example:21118', perms: 31 })

  await sleep(5)
  equal('POST dev-a 仅改 name 200（省略 server/perms）', (await call('POST', '/api/addressbook', { token: aliceToken, body: { device_id: 'dev-a', name: 'Office 1.5' } })).status, 200)
  const merged = await call('GET', '/api/addressbook', { token: aliceToken })
  const mergedA = merged.json.items.find((item) => item.device_id === 'dev-a')
  equal('合并语义：省略的 server/perms 保留旧值', { name: mergedA.name, server: mergedA.server, perms: mergedA.perms }, { name: 'Office 1.5', server: 'office.example:21118', perms: 31 })

  await sleep(5)
  const before = Date.now()
  equal('POST dev-a 显式清空 200', (await call('POST', '/api/addressbook', { token: aliceToken, body: { device_id: 'dev-a', name: 'Office 2', server: '', perms: 0 } })).status, 200)
  const after = await call('GET', '/api/addressbook', { token: aliceToken })
  equal('地址簿仍为 4 条（upsert 不新增行）', after.json.items.length, 4)
  equal('覆盖后 dev-a 排第一（updated_at 更新）', after.json.items[0].device_id, 'dev-a')
  check('覆盖后 updated_at 是当前毫秒', after.json.items[0].updated_at >= before)
  equal('显式空串/0 覆盖生效（不是省略）', { name: after.json.items[0].name, server: after.json.items[0].server, perms: after.json.items[0].perms }, { name: 'Office 2', server: '', perms: 0 })

  // 账号隔离：bob 看不到 alice 的地址簿
  equal('bob 的地址簿为空（账号隔离）', (await call('GET', '/api/addressbook', { token: bobToken })).json, { items: [] })

  equal('DELETE 缺 device_id 400', (await call('DELETE', '/api/addressbook', { token: aliceToken })).status, 400)
  equal('DELETE 空 device_id 400', (await call('DELETE', '/api/addressbook?device_id=', { token: aliceToken })).status, 400)
  const del = await call('DELETE', '/api/addressbook?device_id=dev-a', { token: aliceToken })
  equal('DELETE 200', del.status, 200)
  equal('DELETE 返回 {ok:true}', del.json, { ok: true })
  const afterDel = await call('GET', '/api/addressbook', { token: aliceToken })
  equal('删除后剩 3 条', afterDel.json.items.length, 3)
  check('dev-a 已删除', !afterDel.json.items.some((item) => item.device_id === 'dev-a'))
  equal('重复 DELETE 仍 200（幂等）', (await call('DELETE', '/api/addressbook?device_id=dev-a', { token: aliceToken })).status, 200)
  equal('DELETE 未登录 401', (await call('DELETE', '/api/addressbook?device_id=dev-a')).status, 401)
}

// --- 设备心跳 / 列表 -------------------------------------------------------
{
  equal('设备列表初始为空', (await call('GET', '/api/devices', { token: aliceToken })).json, { items: [] })
  equal('POST 设备缺 device_id 400', (await call('POST', '/api/devices', { token: aliceToken, body: {} })).status, 400)
  equal('POST 设备空 device_id 400', (await call('POST', '/api/devices', { token: aliceToken, body: { device_id: '' } })).status, 400)
  equal('POST 设备 257 字符 400', (await call('POST', '/api/devices', { token: aliceToken, body: { device_id: 'x'.repeat(257) } })).status, 400)
  equal('POST 设备 platform 非字符串 400', (await call('POST', '/api/devices', { token: aliceToken, body: { device_id: 'dev-a', platform: 7 } })).status, 400)

  const t1 = Date.now()
  const hb1 = await call('POST', '/api/devices', { token: aliceToken, body: { device_id: 'dev-a', name: 'PC-1', platform: 'windows' } })
  equal('新设备心跳 200', hb1.status, 200)
  equal('心跳返回 {ok:true}', hb1.json, { ok: true })
  const list1 = await call('GET', '/api/devices', { token: aliceToken })
  equal('设备列表条数 1', list1.json.items.length, 1)
  equal('设备条目字段', KEYS(list1.json.items[0]), ['device_id', 'last_seen', 'name', 'platform'])
  equal('设备字段写入正确', { device_id: list1.json.items[0].device_id, name: list1.json.items[0].name, platform: list1.json.items[0].platform }, { device_id: 'dev-a', name: 'PC-1', platform: 'windows' })
  check('last_seen 是当前毫秒', Number.isInteger(list1.json.items[0].last_seen) && list1.json.items[0].last_seen >= t1 && list1.json.items[0].last_seen <= Date.now())
  const firstSeen = list1.json.items[0].last_seen

  // 60 秒内再次心跳：不应写库（name/platform 的变化被推迟，last_seen 保持不变）
  await sleep(5)
  equal('60 秒内重复心跳 200', (await call('POST', '/api/devices', { token: aliceToken, body: { device_id: 'dev-a', name: 'PC-RENAMED', platform: 'linux' } })).status, 200)
  const rowQuiet = await env.DB.prepare('SELECT name, platform, last_seen FROM td_devices WHERE username = ? AND device_id = ?').bind('alice', 'dev-a').first()
  equal('60 秒内心跳没有写库', { name: rowQuiet.name, platform: rowQuiet.platform, last_seen: Number(rowQuiet.last_seen) }, { name: 'PC-1', platform: 'windows', last_seen: firstSeen })
  equal('60 秒内心跳后列表不变', (await call('GET', '/api/devices', { token: aliceToken })).json.items[0], list1.json.items[0])

  // 把 last_seen 人为拨到 61 秒前，模拟超过 60 秒后的下一次心跳
  env.DB.raw.prepare('UPDATE td_devices SET last_seen = ? WHERE username = ? AND device_id = ?').run(Date.now() - 61_000, 'alice', 'dev-a')
  await sleep(2)
  const t2 = Date.now()
  equal('超过 60 秒后心跳 200', (await call('POST', '/api/devices', { token: aliceToken, body: { device_id: 'dev-a', name: 'PC-RENAMED', platform: 'linux' } })).status, 200)
  const rowFresh = await env.DB.prepare('SELECT name, platform, last_seen FROM td_devices WHERE username = ? AND device_id = ?').bind('alice', 'dev-a').first()
  equal('超过 60 秒后写入 name/platform', { name: rowFresh.name, platform: rowFresh.platform }, { name: 'PC-RENAMED', platform: 'linux' })
  check('超过 60 秒后 last_seen 刷新为当前毫秒', Number(rowFresh.last_seen) >= t2, `last_seen=${rowFresh.last_seen} t2=${t2}`)

  // 59 秒前的心跳仍不写
  const seen59 = Date.now() - 59_000
  env.DB.raw.prepare('UPDATE td_devices SET last_seen = ? WHERE username = ? AND device_id = ?').run(seen59, 'alice', 'dev-a')
  equal('距上次 59 秒时心跳不写库', (await call('POST', '/api/devices', { token: aliceToken, body: { device_id: 'dev-a', name: 'SHOULD-NOT-WRITE' } })).status, 200)
  const row59 = await env.DB.prepare('SELECT name, last_seen FROM td_devices WHERE username = ? AND device_id = ?').bind('alice', 'dev-a').first()
  equal('59 秒内 last_seen/name 均未变', { name: row59.name, last_seen: Number(row59.last_seen) }, { name: 'PC-RENAMED', last_seen: seen59 })

  // 第二台设备，按 last_seen 倒序
  await sleep(5)
  equal('设备 dev-b 心跳 200', (await call('POST', '/api/devices', { token: aliceToken, body: { device_id: 'dev-b', name: 'Laptop', platform: 'macos' } })).status, 200)
  const list2 = await call('GET', '/api/devices', { token: aliceToken })
  equal('设备列表 2 条', list2.json.items.map((item) => item.device_id), ['dev-b', 'dev-a'])
  check('last_seen 倒序成立', list2.json.items[0].last_seen >= list2.json.items[1].last_seen)

  equal('bob 的设备列表为空（账号隔离）', (await call('GET', '/api/devices', { token: bobToken })).json, { items: [] })
  equal('POST 设备未登录 401', (await call('POST', '/api/devices', { body: { device_id: 'dev-c' } })).status, 401)
}

// --- TOTP 双因素认证 --------------------------------------------------------
{
  // 未鉴权 / 401 也要带 CORS 头
  equal('GET /api/totp/setup 无 token → 401', (await call('GET', '/api/totp/setup')).status, 401)
  const totp401 = await call('GET', '/api/totp/setup', { origin: 'https://client.example' })
  equal('TOTP 401 也带 CORS 头', totp401.headers.get('access-control-allow-origin'), 'https://client.example')
  equal('POST /api/totp/enable 无 token → 401', (await call('POST', '/api/totp/enable', { body: { code: '000000' } })).status, 401)
  equal('POST /api/totp/disable 无 token → 401', (await call('POST', '/api/totp/disable', { body: { code: '000000' } })).status, 401)

  // 算法自校验：固定 RFC 向量。secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ（即 "12345678901234567890"），
  // t=59s 时 6 位 code 是 287082。
  const RFC_SECRET = 'GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ'
  const RFC_CODE = '287082'
  const nodeFixed = nodeTotp(RFC_SECRET, 59_000)
  check('测试侧 Node HMAC-SHA1 复现 RFC 向量 287082', nodeFixed === RFC_CODE, nodeFixed)
  check('worker verifyTotp 接受 RFC 固定向量', await verifyTotp(RFC_SECRET, RFC_CODE, { now: 59_000 }))
  check('worker verifyTotp 拒绝错误 code', !(await verifyTotp(RFC_SECRET, '287083', { now: 59_000 })))
  check('worker verifyTotp 接受前 1 个步长（t=29s）', await verifyTotp(RFC_SECRET, RFC_CODE, { now: 29_000 }))
  check('worker verifyTotp 接受后 1 个步长（t=89s）', await verifyTotp(RFC_SECRET, RFC_CODE, { now: 89_000 }))
  check('worker verifyTotp 拒绝 +2 个步长（t=119s）', !(await verifyTotp(RFC_SECRET, RFC_CODE, { now: 119_000 })))
  const codeAt60 = nodeTotp(RFC_SECRET, 60_000)
  check('worker verifyTotp 拒绝 -2 个步长（code 为 counter=2，在 counter=0 校验）', !(await verifyTotp(RFC_SECRET, codeAt60, { now: 0 })))
  check('worker verifyTotp 接受 -1 个步长（code 为 counter=2，在 counter=1 校验）', await verifyTotp(RFC_SECRET, codeAt60, { now: 30_000 }))
  check('worker verifyTotp 拒绝非 6 位数字', !(await verifyTotp(RFC_SECRET, '28708', { now: 59_000 })) && !(await verifyTotp(RFC_SECRET, 'abcdef', { now: 59_000 })))

  // 未 setup / 未启用时的错误分支
  const notSetup = await call('POST', '/api/totp/enable', { token: aliceToken, body: { code: '123456' } })
  equal('enable 未 setup → 400', notSetup.status, 400)
  equal('enable 未 setup 错误文案', notSetup.json, { error: 'totp not set up' })
  const notEnabled = await call('POST', '/api/totp/disable', { token: aliceToken, body: { code: '123456' } })
  equal('disable 未启用 → 400', notEnabled.status, 400)
  equal('disable 未启用错误文案', notEnabled.json, { error: 'totp not enabled' })

  // 1) setup 生成 secret + 合法 URI；2) 再次 setup 覆盖旧 secret
  const setup1 = await call('GET', '/api/totp/setup', { token: aliceToken })
  equal('GET /api/totp/setup 200', setup1.status, 200)
  check('setup secret 是 20 字节 base32（32 位大写无 padding）', /^[A-Z2-7]{32}$/.test(setup1.json?.secret || ''), setup1.json?.secret)
  equal(
    'setup uri 格式正确',
    setup1.json?.uri,
    `otpauth://totp/TailDesk:alice?secret=${setup1.json?.secret}&issuer=TailDesk&algorithm=SHA1&digits=6&period=30`,
  )
  let account = await env.DB.prepare('SELECT totp_secret, totp_enabled FROM td_accounts WHERE username = ?').bind('alice').first()
  equal('setup 写库 totp_secret 且 totp_enabled=0', { totp_secret: account.totp_secret, totp_enabled: Number(account.totp_enabled) }, { totp_secret: setup1.json.secret, totp_enabled: 0 })
  equal('setup 前 me 的 totp_enabled=false', (await call('GET', '/api/me', { token: aliceToken })).json, { username: 'alice', totp_enabled: false })

  const setup2 = await call('GET', '/api/totp/setup', { token: aliceToken })
  equal('再次 setup 200', setup2.status, 200)
  check('再次 setup 生成不同 secret（覆盖旧值）', setup2.json?.secret && setup2.json.secret !== setup1.json.secret)
  account = await env.DB.prepare('SELECT totp_secret, totp_enabled FROM td_accounts WHERE username = ?').bind('alice').first()
  equal('DB 中 totp_secret 被新 secret 覆盖', account.totp_secret, setup2.json.secret)
  equal('覆盖 secret 后仍未启用', Number(account.totp_enabled), 0)

  // 用固定 RFC 向量走一遍 worker 的 enable/disable（把 Date.now 临时固定在 59 秒处）
  const realNow = Date.now
  try {
    await env.DB.prepare('UPDATE td_accounts SET totp_secret = ?, totp_enabled = 0 WHERE username = ?').bind(RFC_SECRET, 'alice').run()
    Date.now = () => 59_000
    const enableVec = await call('POST', '/api/totp/enable', { token: aliceToken, body: { code: '287082' } })
    equal('固定向量 enable 通过（200）', enableVec.status, 200)
    equal('固定向量 enable 返回 {ok:true}', enableVec.json, { ok: true })
    equal('固定向量 enable 后 me 的 totp_enabled=true', (await call('GET', '/api/me', { token: aliceToken })).json, { username: 'alice', totp_enabled: true })
    const loginVec = await call('POST', '/api/login', { body: { username: 'alice', password: 'correct horse battery', totp: '287082' } })
    equal('同一时间步重放固定向量登录 → 401（防重放）', loginVec.status, 401)
    // 下一个时间步再算一个 code（89_000ms → step 2；窗口 ±1 仍能验，且大于 last_step）
    Date.now = () => 89_000
    const code2Vec = nodeTotp(RFC_SECRET, 89_000)
    const loginVec2 = await call('POST', '/api/login', { body: { username: 'alice', password: 'correct horse battery', totp: code2Vec } })
    equal('固定向量下一个时间步登录 200', loginVec2.status, 200)
    Date.now = () => 119_000
    const code3Vec = nodeTotp(RFC_SECRET, 119_000)
    const disableVec = await call('POST', '/api/totp/disable', { token: aliceToken, body: { code: code3Vec } })
    equal('固定向量 disable 通过（200）', disableVec.status, 200)
    equal('固定向量 disable 后 me 的 totp_enabled=false', (await call('GET', '/api/me', { token: aliceToken })).json, { username: 'alice', totp_enabled: false })
  } finally {
    Date.now = realNow
  }

  // 重新 setup，用测试侧独立算出的当前 code 走正常流程。
  // TOTP 现在防重放：同一个时间步只能成功用一次，所以 enable / login / disable
  // 各用一个新时间步（冻结 Date.now 让结果确定）。
  const realNow2 = Date.now
  const stepBase = Math.floor(realNow2() / 30000) * 30000
  let fakeNow = stepBase
  Date.now = () => fakeNow
  try {
    const setup3 = await call('GET', '/api/totp/setup', { token: aliceToken })
    const secret = setup3.json.secret
    const code = nodeTotp(secret, stepBase)
    const wrong = code === '000000' ? '111111' : '000000'

    equal('enable 错 code → 400', (await call('POST', '/api/totp/enable', { token: aliceToken, body: { code: wrong } })).status, 400)
    const wrongEnable = await call('POST', '/api/totp/enable', { token: aliceToken, body: { code: wrong } })
    equal('enable 错 code 错误文案', wrongEnable.json, { error: 'invalid totp code' })
    equal('enable 非 6 位 code → 400', (await call('POST', '/api/totp/enable', { token: aliceToken, body: { code: '12345' } })).status, 400)
    equal('enable 缺 code → 400', (await call('POST', '/api/totp/enable', { token: aliceToken, body: {} })).status, 400)

    const enableOk = await call('POST', '/api/totp/enable', { token: aliceToken, body: { code } })
    equal('enable 正确 code → 200', enableOk.status, 200)
    equal('enable 返回 {ok:true}', enableOk.json, { ok: true })
    equal('启用后 me 的 totp_enabled=true', (await call('GET', '/api/me', { token: aliceToken })).json, { username: 'alice', totp_enabled: true })
    account = await env.DB.prepare('SELECT totp_secret, totp_enabled FROM td_accounts WHERE username = ?').bind('alice').first()
    equal('启用后 DB totp_enabled=1 且 secret 不变', { totp_secret: account.totp_secret, totp_enabled: Number(account.totp_enabled) }, { totp_secret: secret, totp_enabled: 1 })

    const setupAfter = await call('GET', '/api/totp/setup', { token: aliceToken })
    equal('启用后 setup → 409', setupAfter.status, 409)
    equal('启用后 setup 错误文案', setupAfter.json, { error: 'totp already enabled' })

    // 登录扩展
    const noTotp = await call('POST', '/api/login', { body: { username: 'alice', password: 'correct horse battery' } })
    equal('启用 TOTP 后无 totp → 401', noTotp.status, 401)
    equal('无 totp 响应体', noTotp.json, { error: 'totp required', totp_required: true })
    const badTotp = await call('POST', '/api/login', { body: { username: 'alice', password: 'correct horse battery', totp: wrong } })
    equal('启用 TOTP 后错 code → 401', badTotp.status, 401)
    equal('错 code 响应体', badTotp.json, { error: 'invalid totp code', totp_required: true })
    const badPw = await call('POST', '/api/login', { body: { username: 'alice', password: 'wrong password', totp: wrong } })
    equal('密码错仍泄漏统一 401（不暴露 totp_required）', badPw.json, { error: 'invalid username or password' })
    // 防重放：enable 用过的同一个验证码不能再用于登录
    const replay = await call('POST', '/api/login', { body: { username: 'alice', password: 'correct horse battery', totp: code } })
    equal('同一 TOTP 码重放 → 401', replay.status, 401)
    equal('重放响应体', replay.json, { error: 'invalid totp code', totp_required: true })
    // 下一个时间步的新 code
    fakeNow = stepBase + 30000
    const code2 = nodeTotp(secret, fakeNow)
    const withTotp = await call('POST', '/api/login', { body: { username: 'alice', password: 'correct horse battery', totp: code2 } })
    equal('启用 TOTP 后正确 code 登录 200', withTotp.status, 200)
    equal('带 totp 登录响应字段', KEYS(withTotp.json || {}), ['expires_at', 'token', 'username'])
    check('带 totp 登录得到新 token', withTotp.json?.token && /^[A-Za-z0-9_-]{43}$/.test(withTotp.json.token))
    equal('带 totp 登录的 token 可用', (await call('GET', '/api/me', { token: withTotp.json.token })).json, { username: 'alice', totp_enabled: true })

    // disable
    equal('disable 错 code → 400', (await call('POST', '/api/totp/disable', { token: aliceToken, body: { code: wrong } })).status, 400)
    const badDisable = await call('POST', '/api/totp/disable', { token: aliceToken, body: { code: wrong } })
    equal('disable 错 code 错误文案', badDisable.json, { error: 'invalid totp code' })
    fakeNow = stepBase + 60000
    const code3 = nodeTotp(secret, fakeNow)
    const disableOk = await call('POST', '/api/totp/disable', { token: aliceToken, body: { code: code3 } })
    equal('disable 正确 code → 200', disableOk.status, 200)
    equal('disable 返回 {ok:true}', disableOk.json, { ok: true })
    account = await env.DB.prepare('SELECT totp_secret, totp_enabled FROM td_accounts WHERE username = ?').bind('alice').first()
    equal('disable 后清空 secret 且 enabled=0', { totp_secret: account.totp_secret, totp_enabled: Number(account.totp_enabled) }, { totp_secret: '', totp_enabled: 0 })
    equal('disable 后 me 的 totp_enabled=false', (await call('GET', '/api/me', { token: aliceToken })).json, { username: 'alice', totp_enabled: false })
    const loginAfterDisable = await call('POST', '/api/login', { body: { username: 'alice', password: 'correct horse battery' } })
    equal('disable 后登录无需 totp → 200', loginAfterDisable.status, 200)
    equal('disable 后登录响应字段', KEYS(loginAfterDisable.json || {}), ['expires_at', 'token', 'username'])
    equal('disable 后再 disable → 400', (await call('POST', '/api/totp/disable', { token: aliceToken, body: { code: code3 } })).status, 400)
    equal('disable 后再 enable（未 setup）→ 400', (await call('POST', '/api/totp/enable', { token: aliceToken, body: { code: code3 } })).status, 400)
  } finally {
    Date.now = realNow2
  }
}

// --- 请求体上限 16KB --------------------------------------------------------
{
  const big = await call('POST', '/api/login', { rawBody: JSON.stringify({ username: 'alice', password: 'x'.repeat(17_000) }) })
  equal('超过 16KB 的请求体 413', big.status, 413)
  check('413 错误体是 {error}', typeof big.json?.error === 'string')

  // 显式 Content-Length 路径：声明超限就该在读 body 前 413（即使 body 本身很小）
  let headerTest = 'skipped (运行时不允许手工设置 Content-Length)'
  try {
    const request = new Request('http://localhost/api/login', {
      method: 'POST',
      headers: { 'content-type': 'application/json', 'content-length': '20000' },
      body: '{}',
    })
    const response = await worker.fetch(request, env, {})
    equal('Content-Length > 16KB 直接 413', response.status, 413)
    headerTest = 'ok'
  } catch (err) {
    console.log(`SKIP  Content-Length 头路径 — ${err.message}`)
  }
  if (headerTest !== 'ok') console.log(`INFO  Content-Length 头路径: ${headerTest}`)
}

// --- 4096 字节边界内的正常请求不受影响 --------------------------------------
{
  const padded = await call('POST', '/api/login', {
    rawBody: JSON.stringify({ username: 'alice', password: 'correct horse battery', pad: 'x'.repeat(10_000) }),
  })
  equal('10KB 的请求体仍可正常登录', padded.status, 200)
}

// --- 会话过期 / 登出 --------------------------------------------------------
{
  // bob 的 session 改为已过期 → 401
  await env.DB.prepare('UPDATE td_sessions SET expires_at = ? WHERE token_hash = ?').bind(Date.now() - 1, sha256Hex(bobToken)).run()
  equal('过期 session 401', (await call('GET', '/api/me', { token: bobToken })).status, 401)
  equal('过期 session 不能写地址簿', (await call('POST', '/api/addressbook', { token: bobToken, body: { device_id: 'x' } })).status, 401)

  const out = await call('POST', '/api/logout', { token: aliceToken })
  equal('登出 200', out.status, 200)
  equal('登出返回 {ok:true}', out.json, { ok: true })
  equal('登出后旧 token 失效', (await call('GET', '/api/me', { token: aliceToken })).status, 401)
  equal('登出后旧 token 写操作也失效', (await call('POST', '/api/addressbook', { token: aliceToken, body: { device_id: 'x' } })).status, 401)
  check('td_sessions 里该 token 已删除', (await env.DB.prepare('SELECT COUNT(*) AS n FROM td_sessions WHERE token_hash = ?').bind(sha256Hex(aliceToken)).first()).n === 0)

  const relogin = await call('POST', '/api/login', { body: { username: 'alice', password: 'correct horse battery' } })
  equal('登出后可重新登录', relogin.status, 200)
  check('重新登录得到新 token', relogin.json.token !== aliceToken)
  equal('新 token 可用', (await call('GET', '/api/me', { token: relogin.json.token })).json, { username: 'alice', totp_enabled: false })
  equal('新 token 看到的数据还在', (await call('GET', '/api/addressbook', { token: relogin.json.token })).json.items.length, 3)
}

// --- 缺 D1 绑定 -------------------------------------------------------------
{
  const request = new Request('http://localhost/api/login', {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ username: 'alice', password: 'x' }),
  })
  const response = await worker.fetch(request, {}, {})
  equal('未绑定 DB 时 503', response.status, 503)
  const health = await worker.fetch(new Request('http://localhost/api/health'), {}, {})
  equal('未绑定 DB 时 health 仍可用', health.status, 200)
}

// ---------------------------------------------------------------------------
// 汇总
// ---------------------------------------------------------------------------

console.log('')
if (failures === 0) {
  console.log(`ALL PASS — ${checks} checks`)
} else {
  console.log(`FAILED — ${failures} of ${checks} checks failed`)
  process.exitCode = 1
}
