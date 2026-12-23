// 管理后台 + 短 ID 本地冒烟测试（node:sqlite 模拟 D1 + mock R2，不联网）。
// 运行：node test/operator-smoke.mjs
// 测试用固定凭据只属于本地 mock，不是线上管理员凭据。

import { DatabaseSync } from 'node:sqlite'
import { createHmac, pbkdf2Sync } from 'node:crypto'
import { readFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import worker from '../src/index.js'
import { TEST_CAPTCHA_SECRET, createCaptchaHelpers } from './captcha-helper.mjs'

const here = dirname(fileURLToPath(import.meta.url))
const schema = readFileSync(join(here, '..', 'schema.sql'), 'utf8')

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
  const raw = new DatabaseSync(':memory:')
  raw.exec(schema)
  return {
    raw,
    prepare(sql) {
      return new D1Statement(raw, sql)
    },
  }
}

const TEST_TOTP_SECRET = 'JBSWY3DPEHPK3PXPJBSWY3DPEHPK3PXP'
const TEST_BOOTSTRAP = 'local-test-bootstrap-token-not-a-real-secret-0123456789'
const TEST_PASSWORD = 'Local-Test-Operator-Pass-2026!'
const TEST_PASSWORD_2 = 'Local-Test-Operator-Pass-2026-Next!'

const r2 = {
  objects: [
    { key: 'TailDesk-1.2.3-setup.exe', size: 12_000_001 },
    { key: 'TailDesk-1.3.0-setup.exe', size: 22_345_678 },
    { key: 'TailDesk-1.0.9-setup.exe', size: 11_000_000 },
    { key: 'TailDesk-2.0.0-android.apk', size: 9_000_000 },
    { key: 'TailDesk-1.9.9-linux-x86_64.AppImage', size: 55_000_000 },
    { key: 'TailDesk-1.8.0-linux-amd64.deb', size: 40_000_000 },
    { key: 'not-a-release.bin', size: 1 },
  ],
  async list() {
    return { objects: this.objects }
  },
  async get() {
    return null
  },
}

const env = { DB: createD1(), DOWNLOADS: r2, OP_BOOTSTRAP: TEST_BOOTSTRAP }

let checks = 0
let failures = 0
function check(name, condition, detail = '') {
  checks++
  if (condition) console.log(`PASS  ${name}`)
  else {
    failures++
    console.log(`FAIL  ${name}${detail ? ` — ${detail}` : ''}`)
  }
}
function equal(name, actual, expected) {
  const ok = JSON.stringify(actual) === JSON.stringify(expected)
  check(name, ok, `actual=${JSON.stringify(actual)} expected=${JSON.stringify(expected)}`)
}
const OP = { 'X-Requested-With': 'taildesk-operator' }

async function call(method, path, options = {}) {
  const headers = { ...(options.headers || {}) }
  if (options.token) headers.Authorization = `Bearer ${options.token}`
  if (options.cookie) headers.Cookie = `tdop=${options.cookie}`
  if (options.origin) headers.Origin = options.origin
  let body
  if (options.body !== undefined) {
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
  const setCookies = typeof response.headers.getSetCookie === 'function'
    ? response.headers.getSetCookie()
    : [response.headers.get('set-cookie')].filter(Boolean)
  return {
    status: response.status,
    headers: response.headers,
    json,
    text,
    setCookie: setCookies.join('\n'),
    setCookies,
  }
}
function opCall(method, path, cookie, body, extra = {}) {
  const headers = { ...OP, ...(extra.headers || {}) }
  return call(method, path, { headers, cookie, body, origin: extra.origin })
}
function cookieToken(res) {
  const m = /tdop=([^;]+)/.exec(res.setCookie || '')
  return m ? m[1] : ''
}

// ---- 图片验证码（测试侧用同一个 CAPTCHA_SECRET 自解密令牌；生产前端只能拿到密文）----
env.CAPTCHA_SECRET = TEST_CAPTCHA_SECRET
const { pair: captchaPair, withCaptcha, makeToken: makeCaptchaToken } = createCaptchaHelpers(opCall)

// 测试侧独立 TOTP 参考实现（Node crypto），与被测 Worker 的 WebCrypto 实现互验。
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

function resetLock() {
  env.DB.raw.prepare('UPDATE operator SET failed_attempts = 0, locked_until = 0 WHERE id = 1').run()
}
async function registerAndLogin(username, password = 'user-pass-12345') {
  const reg = await call('POST', '/api/register', { body: { username, password } })
  if (reg.status !== 200) throw new Error(`register ${username} failed: ${reg.status}`)
  const login = await call('POST', '/api/login', { body: { username, password } })
  if (login.status !== 200) throw new Error(`login ${username} failed: ${login.status}`)
  return login.json.token
}

async function main() {
  // ----- 页面壳 / 无需登录的部分 -----
  for (const p of ['/lg051222', '/lg051222/']) {
    const page = await call('GET', p)
    check(`页面 ${p} 200`, page.status === 200)
    check(`页面 ${p} content-type`, (page.headers.get('content-type') || '').includes('text/html'))
    check(`页面 ${p} charset=utf-8`, /charset=utf-8/i.test(page.headers.get('content-type') || ''))
    check(`页面 ${p} no-store`, page.headers.get('cache-control') === 'no-store')
    check(`页面 ${p} X-Robots-Tag`, page.headers.get('x-robots-tag') === 'noindex, nofollow')
    check(`页面 ${p} CSP`, /default-src 'none'/.test(page.headers.get('content-security-policy') || ''))
    check(`页面 ${p} 含标题`, page.text.includes('TailDesk 控制台'))
    check(`页面 ${p} 不含 admin 字样`, !/admin/i.test(page.text))
    check(`页面 ${p} 不依赖外网`, !/https?:\/\/(?!taildesk|localhost)/i.test(page.text.replace(/xmlns='http:\/\/www\.w3\.org\/2000\/svg'/g, '')))
  }
  const pagePost = await call('POST', '/lg051222', { body: {} })
  check('POST /lg051222 → 405', pagePost.status === 405)
  const robots = await call('GET', '/robots.txt')
  check('robots.txt 200 且 Disallow /lg051222', robots.status === 200 && robots.text.includes('Disallow: /lg051222') && robots.text.includes('Disallow: /api/lg051222/'))

  // ----- bootstrap -----
  const bootNoCsrf = await call('POST', '/api/lg051222/bootstrap', { body: { token: TEST_BOOTSTRAP, password: TEST_PASSWORD, totp_secret: TEST_TOTP_SECRET } })
  check('bootstrap 缺 CSRF 头 / 异源 → 403', bootNoCsrf.status === 403)
  const bootBadToken = await opCall('POST', '/api/lg051222/bootstrap', '', { token: 'wrong-token', password: TEST_PASSWORD, totp_secret: TEST_TOTP_SECRET })
  equal('bootstrap 错 token → 403', [bootBadToken.status, bootBadToken.json.error], [403, 'invalid token'])
  const bootWeak = await opCall('POST', '/api/lg051222/bootstrap', '', { token: TEST_BOOTSTRAP, password: 'short' })
  equal('bootstrap 弱密码 → 400', [bootWeak.status, bootWeak.json.error], [400, 'invalid password'])
  const bootBadSecret = await opCall('POST', '/api/lg051222/bootstrap', '', { token: TEST_BOOTSTRAP, password: TEST_PASSWORD, totp_secret: 'not-base32!!!' })
  equal('bootstrap 非法 TOTP secret → 400', [bootBadSecret.status, bootBadSecret.json.error], [400, 'invalid totp_secret'])
  const bootOk = await opCall('POST', '/api/lg051222/bootstrap', '', { token: TEST_BOOTSTRAP, password: TEST_PASSWORD, totp_secret: TEST_TOTP_SECRET })
  equal('bootstrap 成功 → 200', [bootOk.status, bootOk.json], [200, { ok: true, username: 'lg051222' }])
  check('bootstrap 响应不回显密码/secret', !bootOk.text.includes(TEST_PASSWORD) && !bootOk.text.includes(TEST_TOTP_SECRET))
  const bootAgain = await opCall('POST', '/api/lg051222/bootstrap', '', { token: TEST_BOOTSTRAP, password: TEST_PASSWORD, totp_secret: TEST_TOTP_SECRET })
  equal('bootstrap 重复使用 → 409', [bootAgain.status, bootAgain.json.error], [409, 'already initialized'])
  const opRow = env.DB.raw.prepare('SELECT * FROM operator WHERE id = 1').get()
  check('operator 行写入且单行', !!opRow && opRow.username === 'lg051222' && opRow.iterations === 100000)
  check('operator 明文密码未落库', opRow.password_hash !== TEST_PASSWORD && !JSON.stringify(opRow).includes(TEST_PASSWORD))
  check('operator TOTP secret 已存', opRow.totp_secret === TEST_TOTP_SECRET)
  // 本地用 Node PBKDF2 独立复算库里的 hash（验证哈希格式/迭代次数/盐一致）。
  const localHash = pbkdf2Sync(TEST_PASSWORD, Buffer.from(opRow.password_salt, 'base64'), opRow.iterations, 32, 'sha256').toString('base64')
  check('operator 密码 hash = PBKDF2-SHA256(salt, 100000)', localHash === opRow.password_hash)
  // 缺 OP_BOOTSTRAP 时禁用
  const savedSecret = env.OP_BOOTSTRAP
  delete env.OP_BOOTSTRAP
  const bootDisabled = await opCall('POST', '/api/lg051222/bootstrap', '', { token: TEST_BOOTSTRAP, password: TEST_PASSWORD })
  equal('未配置 OP_BOOTSTRAP → 503', [bootDisabled.status, bootDisabled.json.error], [503, 'bootstrap disabled'])
  env.OP_BOOTSTRAP = savedSecret

  // ----- 未登录 / CSRF / 登录失败锁定 -----
  for (const [method, path] of [
    ['GET', '/api/lg051222/me'], ['GET', '/api/lg051222/stats'], ['GET', '/api/lg051222/users'],
    ['GET', '/api/lg051222/devices'], ['GET', '/api/lg051222/audit'], ['GET', '/api/lg051222/releases'],
    ['GET', '/api/lg051222/shortids'], ['POST', '/api/lg051222/password'],
  ]) {
    const r = await call(method, path, { headers: OP, body: method === 'POST' ? {} : undefined })
    check(`未登录 ${method} ${path} → 401`, r.status === 401)
  }
  const loginNoCsrf = await call('POST', '/api/lg051222/login', { body: { password: TEST_PASSWORD, totp: '000000' } })
  equal('login 无 CSRF 头/Origin → 403', [loginNoCsrf.status, loginNoCsrf.json.error], [403, 'cross-origin request blocked'])
  const loginEvilOrigin = await call('POST', '/api/lg051222/login', { body: { password: TEST_PASSWORD, totp: '000000' }, origin: 'https://evil.example' })
  check('login 异源 Origin → 403', loginEvilOrigin.status === 403)
  const loginSameOrigin = await call('POST', '/api/lg051222/login', { body: { password: 'wrong-password', totp: '000000' }, origin: 'http://localhost' })
  check('login 同源 Origin 无自定义头可进入校验 → 401', loginSameOrigin.status === 401)
  resetLock()

  // ----- 图片验证码 -----
  const cap0 = await opCall('GET', '/api/lg051222/captcha', '')
  check('GET /captcha → 200', cap0.status === 200)
  check('captcha 返回 PNG data URL', typeof cap0.json.image === 'string' && cap0.json.image.startsWith('data:image/png;base64,'))
  check('captcha PNG magic bytes 89 50 4E 47', Buffer.from(cap0.json.image.split(',')[1], 'base64').subarray(0, 4).toString('hex') === '89504e47')
  check('captcha 返回 token', typeof cap0.json.token === 'string' && cap0.json.token.length > 40)
  equal('captcha 声明 3 分钟过期', cap0.json.expires_in, 180)
  check('captcha 返回 twofa_enabled=true（测试库启用了 TOTP）', cap0.json.twofa_enabled === true)
  check('captcha 响应 no-store', (cap0.headers.get('cache-control') || '').includes('no-store'))
  check('captcha 公开可访问（无 Cookie 也 200）', !cap0.json.error)

  const wrongCaptcha = await captchaPair()
  const wrongCaptchaRes = await opCall('POST', '/api/lg051222/login', '', { password: TEST_PASSWORD, captcha: 'ZZZZZ', captcha_token: wrongCaptcha.captcha_token })
  equal('验证码错误 → 401 captcha', [wrongCaptchaRes.status, wrongCaptchaRes.json.error], [401, 'captcha'])
  equal('验证码错误计入失败次数', env.DB.raw.prepare('SELECT failed_attempts FROM operator WHERE id = 1').get().failed_attempts, 1)
  check('验证码失败写审计', !!env.DB.raw.prepare("SELECT id FROM op_audit_log WHERE detail = 'bad_captcha_mismatch'").get())
  resetLock()

  const expiredToken = await makeCaptchaToken('ABCDE', Date.now() - 1000)
  const expiredRes = await opCall('POST', '/api/lg051222/login', '', { password: TEST_PASSWORD, captcha: 'ABCDE', captcha_token: expiredToken })
  equal('过期验证码 → 401 captcha_expired', [expiredRes.status, expiredRes.json.error], [401, 'captcha_expired'])
  check('过期验证码写审计', !!env.DB.raw.prepare("SELECT id FROM op_audit_log WHERE detail = 'captcha_expired'").get())
  resetLock()

  const tamperedToken = await makeCaptchaToken('ABCDE', Date.now() + 60_000)
  const tamperedRes = await opCall('POST', '/api/lg051222/login', '', { password: TEST_PASSWORD, captcha: 'ABCDE', captcha_token: tamperedToken.slice(0, -2) + 'zz' })
  equal('篡改令牌 → 401 captcha', [tamperedRes.status, tamperedRes.json.error], [401, 'captcha'])
  resetLock()

  // 一次性：令牌通过验证后即消费，即使密码错也不能再用
  const once = await captchaPair()
  const onceFirst = await opCall('POST', '/api/lg051222/login', '', { password: 'definitely-wrong', ...once })
  equal('令牌首次使用（密码错）→ 401 invalid credentials', [onceFirst.status, onceFirst.json.error], [401, 'invalid credentials'])
  resetLock()
  const onceAgain = await opCall('POST', '/api/lg051222/login', '', { password: TEST_PASSWORD, totp: nodeTotp(TEST_TOTP_SECRET), ...once })
  equal('同一验证码令牌二次使用 → 401 captcha', [onceAgain.status, onceAgain.json.error], [401, 'captcha'])
  resetLock()

  const loginHeaders = { 'CF-Connecting-IP': '10.1.1.1' }
  for (let i = 1; i <= 5; i++) {
    const r = await opCall('POST', '/api/lg051222/login', '', await withCaptcha({ password: 'definitely-wrong', totp: '000000' }), { headers: loginHeaders })
    equal(`错误密码第 ${i} 次 → 401`, r.status, 401)
    if (i === 5) check('第 5 次失败返回 locked 提示', r.json.locked === true && r.json.retry_after === 900)
  }
  const lockedAttempt = await opCall('POST', '/api/lg051222/login', '', { password: TEST_PASSWORD, totp: nodeTotp(TEST_TOTP_SECRET) }, { headers: loginHeaders })
  check('锁定期间即使密码+TOTP 正确也 429', lockedAttempt.status === 429 && lockedAttempt.json.error === 'locked' && lockedAttempt.json.retry_after > 0)
  check('锁定响应带 Retry-After', Number(lockedAttempt.headers.get('retry-after')) > 0)
  resetLock()

  const missingTotp = await opCall('POST', '/api/lg051222/login', '', await withCaptcha({ password: TEST_PASSWORD }))
  check('密码正确但缺 TOTP → 401 totp required', missingTotp.status === 401 && missingTotp.json.error === 'totp required' && missingTotp.json.totp_required === true)
  const wrongTotp = await opCall('POST', '/api/lg051222/login', '', await withCaptcha({ password: TEST_PASSWORD, totp: '000000' }))
  equal('密码正确但 TOTP 错 → 401', [wrongTotp.status, wrongTotp.json.error], [401, 'invalid credentials'])
  equal('TOTP 错后失败计数 +1', env.DB.raw.prepare('SELECT failed_attempts FROM operator WHERE id = 1').get().failed_attempts, 1)
  resetLock()

  // 正确登录（TOTP 由测试侧独立实现生成，验证 Worker WebCrypto 实现互通）
  const codeNow = nodeTotp(TEST_TOTP_SECRET)
  const loginOk = await opCall('POST', '/api/lg051222/login', '', await withCaptcha({ password: TEST_PASSWORD, totp: codeNow }), { headers: { 'CF-Connecting-IP': '10.1.1.2' } })
  equal('正确密码+TOTP 登录 → 200', [loginOk.status, loginOk.json.ok, loginOk.json.username], [200, true, 'lg051222'])
  const cookieA = cookieToken(loginOk)
  check('登录返回 tdop Cookie', cookieA.length >= 32)
  const sc = loginOk.setCookie
  check('Cookie 含 HttpOnly', /HttpOnly/i.test(sc))
  check('Cookie 含 Secure', /Secure/i.test(sc))
  check('Cookie 含 SameSite=Strict', /SameSite=Strict/i.test(sc))
  check('Cookie 含 Path=/ 与 Max-Age=7200', /Path=\//.test(sc) && /Max-Age=7200/.test(sc))
  check('登录响应不回显 token 明文到 body', !JSON.stringify(loginOk.json).includes(cookieA))
  check('op_sessions 只存 token 的 SHA-256（不存明文）', !env.DB.raw.prepare('SELECT token_hash FROM op_sessions').all().some((r) => r.token_hash === cookieA))

  // 同一 TOTP 验证码重放被拒
  const replay = await opCall('POST', '/api/lg051222/login', '', await withCaptcha({ password: TEST_PASSWORD, totp: codeNow }), { headers: { 'CF-Connecting-IP': '10.1.1.3' } })
  equal('同一 TOTP 码重放 → 401', [replay.status, replay.json.error], [401, 'invalid credentials'])
  check('重放失败被审计为 totp_replay', !!env.DB.raw.prepare("SELECT id FROM op_audit_log WHERE action = 'op.login.fail' AND detail = 'totp_replay'").get())
  resetLock()

  // 第二个会话（用下一时间步验证码；±1 步窗口）
  const nextCode = nodeTotp(TEST_TOTP_SECRET, Date.now() + 30000)
  const loginB = await opCall('POST', '/api/lg051222/login', '', await withCaptcha({ password: TEST_PASSWORD, totp: nextCode }), { headers: { 'CF-Connecting-IP': '10.1.1.4' } })
  check('下一时间步 TOTP 登录（窗口内）→ 200', loginB.status === 200)
  const cookieB = cookieToken(loginB)
  check('第二个会话 token 不同', !!cookieB && cookieB !== cookieA)

  // /me + 滑动续期
  const meNoCookie = await call('GET', '/api/lg051222/me')
  equal('/me 无 Cookie → 401', [meNoCookie.status, meNoCookie.json.error], [401, 'unauthorized'])
  const meOk = await call('GET', '/api/lg051222/me', { cookie: cookieA })
  equal('/me 带 Cookie → {username, twofa_enabled}', [meOk.status, meOk.json], [200, { username: 'lg051222', twofa_enabled: true }])
  env.DB.raw.prepare('UPDATE op_sessions SET last_seen_at = ?, expires_at = ? WHERE 1 = 1').run(Date.now() - 31 * 60 * 1000, Date.now() + 10 * 60 * 1000)
  const meRenew = await call('GET', '/api/lg051222/me', { cookie: cookieA })
  check('活跃会话滑动续期并重发 Cookie', meRenew.status === 200 && /tdop=/.test(meRenew.setCookie) && /Max-Age=7200/.test(meRenew.setCookie))
  const renewedExpiry = env.DB.raw.prepare('SELECT MAX(expires_at) AS t FROM op_sessions').get().t
  check('当前会话过期时间已延长（> 1 小时）', Number(renewedExpiry) > Date.now() + 60 * 60 * 1000)
  const meGet = await opCall('GET', '/api/lg051222/me', cookieA)
  equal('GET 非写操作无需 CSRF 自定义头', [meGet.status, meGet.json], [200, { username: 'lg051222', twofa_enabled: true }])
  const mePost = await call('POST', '/api/lg051222/password', { cookie: cookieA, body: {} })
  equal('已登录但写操作缺 CSRF 头 → 403', [mePost.status, mePost.json.error], [403, 'cross-origin request blocked'])
  const badPath = await opCall('GET', '/api/lg051222/does-not-exist', cookieA)
  equal('未知管理接口 → 404', badPath.status, 404)
  const wrongMethod = await opCall('GET', '/api/lg051222/login', cookieA)
  equal('管理接口方法不对 → 405', wrongMethod.status, 405)
  check('405 带 Allow 头', (wrongMethod.headers.get('allow') || '').includes('POST'))

  // ----- 普通用户 & 数据准备 -----
  const aliceToken0 = await registerAndLogin('alice')
  const bobToken = await registerAndLogin('bob')
  const daveToken = await registerAndLogin('dave')
  const hb = (token, device_id, name, platform) => call('POST', '/api/devices', { token, body: { device_id, name, platform } })
  check('alice 设备 1 心跳', (await hb(aliceToken0, 'alice-pc', 'Alice PC', 'windows')).status === 200)
  check('alice 设备 2 心跳', (await hb(aliceToken0, 'alice-phone', 'Alice Phone', 'android')).status === 200)
  check('bob 设备心跳', (await hb(bobToken, 'alice-pc', 'Bob Linux', 'linux')).status === 200) // 与 alice 相同 device_id，不同归属
  // 普通用户 Bearer token 不能访问管理接口
  const userOnOp = await call('GET', '/api/lg051222/stats', { token: aliceToken0 })
  equal('普通用户 Bearer token 调管理接口 → 401', userOnOp.status, 401)
  const userOnOp2 = await call('GET', '/api/lg051222/stats', { token: aliceToken0, cookie: 'x'.repeat(43) })
  equal('普通用户 token + 伪造 Cookie → 401', userOnOp2.status, 401)

  // ----- 概览 stats / releases / update -----
  const stats = await opCall('GET', '/api/lg051222/stats', cookieA)
  check('stats 200', stats.status === 200)
  equal('stats 用户总数', stats.json.users_total, 3)
  equal('stats 设备总数', stats.json.devices_total, 3)
  equal('stats 在线设备', stats.json.devices_online, 3)
  equal('stats 今日新增', stats.json.today_registrations, 3)
  check('stats 最近登录含 alice/bob/dave', ['alice', 'bob', 'dave'].every((u) => stats.json.recent_logins.some((l) => l.username === u)))
  equal('stats 平台分布', stats.json.device_platforms, [
    { platform: 'android', count: 1 }, { platform: 'linux', count: 1 }, { platform: 'windows', count: 1 },
  ])
  check('stats 含 releases 且 windows=1.3.0', stats.json.releases && stats.json.releases.windows.version === '1.3.0')
  check('stats 不返回任何敏感字段', !/password|totp_secret|salt|"hash"|token/i.test(JSON.stringify(stats.json)))
  const rel = await opCall('GET', '/api/lg051222/releases', cookieA)
  check('releases 200', rel.status === 200)
  equal('releases windows 最新', [rel.json.platforms.windows.version, rel.json.platforms.windows.file, rel.json.platforms.windows.size], ['1.3.0', 'TailDesk-1.3.0-setup.exe', 22_345_678])
  equal('releases android 最新', rel.json.platforms.android.version, '2.0.0')
  equal('releases linux 最新', rel.json.platforms.linux.version, '1.9.9')
  equal('releases macos 无包 → null', rel.json.platforms.macos, null)
  check('releases 下载 URL 正确', rel.json.platforms.windows.url === 'http://localhost/download/TailDesk-1.3.0-setup.exe')
  const updateLatest = await call('GET', '/api/update/latest?platform=windows')
  equal('/api/update/latest 修复版本比较后可用', [updateLatest.status, updateLatest.json.version], [200, '1.3.0'])
  const updatePlatforms = await call('GET', '/api/update/platforms')
  equal('/api/update/platforms 正常', [updatePlatforms.status, updatePlatforms.json.platforms.windows.version], [200, '1.3.0'])

  // ----- 用户列表 / 详情 / 搜索 / 分页 -----
  const users = await opCall('GET', '/api/lg051222/users?page=1&page_size=2', cookieA)
  check('users 200 分页', users.status === 200 && users.json.items.length === 2 && users.json.total === 3 && users.json.page_size === 2)
  const allUsers = await opCall('GET', '/api/lg051222/users?page=1&page_size=20', cookieA)
  const allowedUserKeys = ['addressbook_count', 'created_at', 'deleted', 'deleted_at', 'device_count', 'disabled', 'id', 'last_login', 'totp_enabled', 'username']
  const usersItemKeys = [...new Set(allUsers.json.items.flatMap((u) => Object.keys(u)))].sort()
  check('users 列表字段白名单（无 hash/salt/totp_secret）', usersItemKeys.every((k) => allowedUserKeys.includes(k)), usersItemKeys.join(','))
  check('users 列表无敏感关键词', !/password|totp_secret|"salt"|"hash"|token/i.test(allUsers.text))
  const aliceListItem = allUsers.json.items.find((u) => u.username === 'alice')
  check('users 列表 alice 设备数=2 且有 last_login', aliceListItem && aliceListItem.device_count === 2 && aliceListItem.last_login > 0)
  const searchUsers = await opCall('GET', '/api/lg051222/users?q=ali', cookieA)
  check('users 搜索 q=ali → 1 条 alice', searchUsers.json.total === 1 && searchUsers.json.items[0].username === 'alice')
  const wildcardSearch = await opCall('GET', '/api/lg051222/users?q=%25', cookieA)
  equal('users 搜索 % 被转义（不当通配符）', wildcardSearch.json.total, 0)
  const aliceDetail = await opCall('GET', '/api/lg051222/users/alice', cookieA)
  check('user 详情 200 且带 2 台设备', aliceDetail.status === 200 && aliceDetail.json.devices.length === 2 && aliceDetail.json.user.username === 'alice')
  check('user 详情设备含 online 字段', aliceDetail.json.devices.every((d) => typeof d.online === 'boolean'))
  check('user 详情无敏感字段', !/password|totp_secret|"salt"|"hash"|token/i.test(aliceDetail.text))
  const user404 = await opCall('GET', '/api/lg051222/users/nobody-here', cookieA)
  equal('不存在用户 → 404', user404.status, 404)

  // ----- 禁用 / 启用 -----
  const disableNoConfirm = await opCall('POST', '/api/lg051222/users/alice/disable', cookieA, {})
  equal('禁用缺 confirm → 400', [disableNoConfirm.status, disableNoConfirm.json.error], [400, 'confirm required'])
  const disableOk = await opCall('POST', '/api/lg051222/users/alice/disable', cookieA, { confirm: true })
  check('禁用 alice 200', disableOk.status === 200 && disableOk.json.disabled === true)
  const aliceMeDisabled = await call('GET', '/api/me', { token: aliceToken0 })
  check('禁用后 alice 旧 token 失效（/api/me 401）', aliceMeDisabled.status === 401)
  const aliceLoginDisabled = await call('POST', '/api/login', { body: { username: 'alice', password: 'user-pass-12345' } })
  check('禁用后 alice 无法登录（401）', aliceLoginDisabled.status === 401)
  const listDisabled = await opCall('GET', '/api/lg051222/users?q=alice', cookieA)
  check('用户列表显示 alice 已禁用', listDisabled.json.items[0].disabled === true)
  const statsDisabled = await opCall('GET', '/api/lg051222/stats', cookieA)
  equal('stats 禁用数=1', statsDisabled.json.users_disabled, 1)
  const enableOk = await opCall('POST', '/api/lg051222/users/alice/enable', cookieA, { confirm: true })
  check('启用 alice 200', enableOk.status === 200 && enableOk.json.disabled === false)
  const aliceLoginEnabled = await call('POST', '/api/login', { body: { username: 'alice', password: 'user-pass-12345' } })
  check('启用后 alice 恢复登录', aliceLoginEnabled.status === 200)
  const aliceToken1 = aliceLoginEnabled.json.token

  // ----- 重置密码（一次性明文） -----
  const resetNoConfirm = await opCall('POST', '/api/lg051222/users/alice/reset-password', cookieA, {})
  equal('重置密码缺 confirm → 400', resetNoConfirm.status, 400)
  const resetPw = await opCall('POST', '/api/lg051222/users/alice/reset-password', cookieA, { confirm: true })
  check('重置密码 200 且返回临时密码', resetPw.status === 200 && typeof resetPw.json.temp_password === 'string' && resetPw.json.temp_password.length === 16)
  check('重置密码响应 no-store', resetPw.headers.get('cache-control') === 'no-store')
  const tempPassword = resetPw.json.temp_password
  check('旧密码失效', (await call('POST', '/api/login', { body: { username: 'alice', password: 'user-pass-12345' } })).status === 401)
  check('旧会话失效', (await call('GET', '/api/me', { token: aliceToken1 })).status === 401)
  const aliceLoginTemp = await call('POST', '/api/login', { body: { username: 'alice', password: tempPassword } })
  check('临时密码可登录', aliceLoginTemp.status === 200)
  const aliceToken = aliceLoginTemp.json.token
  // 临时密码不应出现在审计日志或 DB 明文字段
  check('临时密码不写审计日志', !env.DB.raw.prepare('SELECT detail FROM op_audit_log').all().some((r) => String(r.detail).includes(tempPassword)))

  // ----- 重置两步验证 -----
  const setup = await call('GET', '/api/totp/setup', { token: aliceToken })
  check('alice 生成 TOTP secret', setup.status === 200 && !!setup.json.secret)
  const enableTotp = await call('POST', '/api/totp/enable', { token: aliceToken, body: { code: nodeTotp(setup.json.secret) } })
  check('alice 启用 TOTP', enableTotp.status === 200)
  const resetTotp = await opCall('POST', '/api/lg051222/users/alice/reset-totp', cookieA, { confirm: true })
  check('管理员重置 alice 两步验证 200', resetTotp.status === 200 && resetTotp.json.totp_enabled === false)
  const aliceRow = env.DB.raw.prepare('SELECT totp_secret, totp_enabled, totp_last_step FROM td_accounts WHERE username = ?').get('alice')
  check('reset-totp 清空 secret/enabled/last_step', aliceRow.totp_secret === '' && aliceRow.totp_enabled === 0 && aliceRow.totp_last_step === 0)
  const aliceLoginNoTotp = await call('POST', '/api/login', { body: { username: 'alice', password: tempPassword } })
  check('重置 TOTP 后 alice 仅凭密码可登录', aliceLoginNoTotp.status === 200)
  const aliceTokenFresh = aliceLoginNoTotp.json.token

  // ----- 短 ID claim / resolve -----
  const addr1 = 'tc' + 'a1b2c3d4e5f6g7h8i9j0k1l2m3n4o5p6q7r8s9t0'
  const claimNoAuth = await call('POST', '/api/shortid/claim', { body: { address: addr1, name: 'Home PC', platform: 'windows' } })
  equal('短 ID claim 未登录 → 401', claimNoAuth.status, 401)
  const claimBadAddr = await call('POST', '/api/shortid/claim', { token: aliceTokenFresh, body: { address: 'tc123', name: 'x' } })
  equal('claim 非法地址 → 400', [claimBadAddr.status, claimBadAddr.json.error], [400, 'invalid address'])
  const claimNotTc = await call('POST', '/api/shortid/claim', { token: aliceTokenFresh, body: { address: 'x'.repeat(40) } })
  equal('claim 非 tc 开头 → 400', claimNotTc.status, 400)
  const claimBadName = await call('POST', '/api/shortid/claim', { token: aliceTokenFresh, body: { address: addr1, name: 123 } })
  equal('claim 非法 name → 400', claimBadName.status, 400)
  const claimBadPlatform = await call('POST', '/api/shortid/claim', { token: aliceTokenFresh, body: { address: addr1, platform: 'bad platform!' } })
  equal('claim 非法 platform → 400', claimBadPlatform.status, 400)
  const claim1 = await call('POST', '/api/shortid/claim', { token: aliceTokenFresh, body: { address: addr1, name: 'Home PC', platform: 'windows' } })
  check('claim 新地址 200', claim1.status === 200)
  const shortId = claim1.json.short_id
  check('short_id 是 9 位数字且首位非 0', /^[1-9]\d{8}$/.test(shortId || ''), shortId)
  equal('claim 返回 {short_id, address}', [claim1.json.address, Object.keys(claim1.json).sort().join(',')], [addr1, 'address,short_id'])
  const claim2 = await call('POST', '/api/shortid/claim', { token: aliceTokenFresh, body: { address: addr1, name: 'Home PC 2', platform: 'windows' } })
  check('同账号重复 claim 幂等（同一 short_id）', claim2.status === 200 && claim2.json.short_id === shortId)
  const claimBob = await call('POST', '/api/shortid/claim', { token: bobToken, body: { address: addr1, name: 'Bob renamed', platform: 'linux' } })
  check('另一账号上报同地址返回同一 short_id', claimBob.status === 200 && claimBob.json.short_id === shortId)
  const shortRow = env.DB.raw.prepare('SELECT * FROM short_ids WHERE short_id = ?').get(shortId)
  check('short_ids 行字段/归属更新', shortRow.address === addr1 && shortRow.name === 'Bob renamed' && shortRow.platform === 'linux' && shortRow.owner === 'bob' && shortRow.created_at > 0 && shortRow.last_seen > 0)
  check('audit 记录 shortid.rebind', !!env.DB.raw.prepare("SELECT id FROM op_audit_log WHERE action = 'shortid.rebind' AND target_id = ?").get(shortId))

  const formattedId = `${shortId.slice(0, 3)}-${shortId.slice(3, 6)} ${shortId.slice(6)}`
  const resolve1 = await call('GET', `/api/shortid/resolve?id=${encodeURIComponent(formattedId)}`)
  check('resolve 带空格/连字符 → 200', resolve1.status === 200)
  equal('resolve 返回字段白名单', resolve1.json, { short_id: shortId, address: addr1, name: 'Bob renamed', platform: 'linux' })
  check('resolve Cache-Control: public, max-age=60', resolve1.headers.get('cache-control') === 'public, max-age=60')
  check('resolve 无 CORS 头', resolve1.headers.get('access-control-allow-origin') === null)
  for (const bad of ['12345', 'abcdefghi', '1234567890', '12345678', '', '123-456-78']) {
    const r = await call('GET', `/api/shortid/resolve?id=${encodeURIComponent(bad)}`)
    equal(`resolve 非法 id "${bad}" → 400 bad id`, [r.status, r.json.error], [400, 'bad id'])
  }
  const notFound = await call('GET', '/api/shortid/resolve?id=000000001')
  equal('resolve 不存在 → 404', [notFound.status, notFound.json.error], [404, 'not found'])
  check('404 也 no-store', notFound.headers.get('cache-control') === 'no-store')

  // resolve 内存限流：每 IP 每分钟 60 次
  const rlHeaders = { 'CF-Connecting-IP': '10.9.9.9' }
  let rlBlockedAt = 0
  for (let i = 1; i <= 61; i++) {
    const r = await call('GET', '/api/shortid/resolve?id=000000002', { headers: rlHeaders })
    if (r.status === 429) { rlBlockedAt = i; check('resolve 429 带 Retry-After', Number(r.headers.get('retry-after')) > 0); break }
  }
  equal('resolve 每 IP 每分钟 60 次，第 61 次 429', rlBlockedAt, 61)
  const otherIp = await call('GET', `/api/shortid/resolve?id=${shortId}`, { headers: { 'CF-Connecting-IP': '10.9.9.10' } })
  check('限流按 IP 隔离，其它 IP 正常', otherIp.status === 200)

  // claim 每账号每小时 60 次
  const addrRate = 'tc' + 'r'.repeat(40)
  let claimBlockedAt = 0
  for (let i = 1; i <= 61; i++) {
    const r = await call('POST', '/api/shortid/claim', { token: daveToken, body: { address: addrRate, name: 'Rate Test', platform: 'android' } })
    if (r.status === 429) { claimBlockedAt = i; check('claim 429 带 Retry-After', Number(r.headers.get('retry-after')) > 0); break }
    if (i === 1) check('dave 首次 claim 200', r.status === 200)
  }
  equal('claim 每账号每小时 60 次，第 61 次 429', claimBlockedAt, 61)
  const aliceClaimOther = await call('POST', '/api/shortid/claim', { token: aliceTokenFresh, body: { address: 'tc' + 'z'.repeat(40), name: 'Other', platform: 'macos' } })
  check('claim 限流按账号隔离（alice 仍可 claim）', aliceClaimOther.status === 200)

  // 管理端短 ID 列表 / 查询 / 解绑
  const adminShort = await opCall('GET', '/api/lg051222/shortids?page=1&page_size=50', cookieA)
  check('管理短 ID 列表 200', adminShort.status === 200 && adminShort.json.total >= 3)
  check('管理短 ID 列表含绑定字段', adminShort.json.items.some((s) => s.short_id === shortId && s.address === addr1 && s.owner === 'bob' && s.name === 'Bob renamed'))
  const adminShortSearch = await opCall('GET', `/api/lg051222/shortids?q=${encodeURIComponent(shortId)}`, cookieA)
  check('管理短 ID 搜索短 ID 命中', adminShortSearch.json.total === 1 && adminShortSearch.json.items[0].short_id === shortId)
  const adminResolveAddr = await opCall('GET', `/api/lg051222/shortids/resolve?address=${encodeURIComponent(addr1)}`, cookieA)
  check('管理端按地址查询 200', adminResolveAddr.status === 200 && adminResolveAddr.json.item.short_id === shortId)
  const adminResolveBad = await opCall('GET', '/api/lg051222/shortids/resolve?address=nope', cookieA)
  check('管理端按地址查询非法 → 400', adminResolveBad.status === 400)
  const delNoConfirm = await opCall('DELETE', `/api/lg051222/shortids/${shortId}`, cookieA, {})
  equal('解绑短 ID 缺 confirm → 400', delNoConfirm.status, 400)
  const delOk = await opCall('DELETE', `/api/lg051222/shortids/${shortId}`, cookieA, { confirm: true })
  check('解绑短 ID 200', delOk.status === 200 && delOk.json.ok === true)
  equal('解绑后公开 resolve → 404', (await call('GET', `/api/shortid/resolve?id=${shortId}`, { headers: { 'CF-Connecting-IP': '10.9.9.11' } })).status, 404)
  equal('再次解绑 → 404', (await opCall('DELETE', `/api/lg051222/shortids/${shortId}`, cookieA, { confirm: true })).status, 404)
  check('audit 记录 shortid.unbind', !!env.DB.raw.prepare("SELECT id FROM op_audit_log WHERE action = 'shortid.unbind' AND target_id = ?").get(shortId))

  // ----- 设备管理 -----
  const devList = await opCall('GET', '/api/lg051222/devices?page=1&page_size=50', cookieA)
  check('devices 列表 200 共 3 台', devList.status === 200 && devList.json.total === 3 && devList.json.items.length === 3)
  check('devices 列表不含敏感字段', !/password|totp_secret|"salt"|"hash"|token/i.test(devList.text))
  const alicePhone = devList.json.items.find((d) => d.username === 'alice' && d.device_id === 'alice-phone')
  const bobPc = devList.json.items.find((d) => d.username === 'bob' && d.device_id === 'alice-pc')
  check('同 device_id 不同归属两台设备都存在且 id 不同', alicePhone && bobPc && alicePhone.id !== bobPc.id)
  const devSearch = await opCall('GET', '/api/lg051222/devices?q=Bob', cookieA)
  check('devices 搜索设备名命中', devSearch.json.total === 1 && devSearch.json.items[0].username === 'bob')
  const devDelNoConfirm = await opCall('DELETE', `/api/lg051222/devices/${encodeURIComponent(alicePhone.id)}`, cookieA, {})
  check('解绑设备缺 confirm → 400', devDelNoConfirm.status === 400)
  const devDel = await opCall('DELETE', `/api/lg051222/devices/${encodeURIComponent(alicePhone.id)}`, cookieA, { confirm: true })
  check('解绑设备 alice-phone 200', devDel.status === 200 && devDel.json.username === 'alice' && devDel.json.device_id === 'alice-phone')
  const bobStill = env.DB.raw.prepare('SELECT COUNT(*) AS c FROM td_devices WHERE username = ? AND device_id = ?').get('bob', 'alice-pc')
  const aliceStill = env.DB.raw.prepare('SELECT COUNT(*) AS c FROM td_devices WHERE username = ? AND device_id = ?').get('alice', 'alice-pc')
  check('只删除目标归属的设备（bob 的 alice-pc 仍在、alice 的 alice-pc 未动）', bobStill.c === 1 && aliceStill.c === 1)
  equal('再次解绑同一设备 → 404', (await opCall('DELETE', `/api/lg051222/devices/${encodeURIComponent(alicePhone.id)}`, cookieA, { confirm: true })).status, 404)
  const devBadId = await opCall('DELETE', '/api/lg051222/devices/not-a-valid-id', cookieA, { confirm: true })
  equal('非法设备标识 → 400', devBadId.status, 400)
  const aliceDetail2 = await opCall('GET', '/api/lg051222/users/alice', cookieA)
  check('删除设备后 alice 详情只剩 1 台设备', aliceDetail2.json.devices.length === 1 && aliceDetail2.json.devices[0].device_id === 'alice-pc')
  const stats2 = await opCall('GET', '/api/lg051222/stats', cookieA)
  equal('stats 设备总数随解绑减少', stats2.json.devices_total, 2)

  // ----- 删除用户（软删） -----
  const delUserNoConfirm = await opCall('DELETE', '/api/lg051222/users/bob', cookieA, {})
  equal('删除用户缺 confirm → 400', delUserNoConfirm.status, 400)
  const delUser = await opCall('DELETE', '/api/lg051222/users/bob', cookieA, { confirm: true })
  check('软删除 bob 200', delUser.status === 200 && delUser.json.deleted === true && delUser.json.soft === true)
  check('删除后 bob 旧 token 失效', (await call('GET', '/api/me', { token: bobToken })).status === 401)
  check('删除后 bob 无法登录', (await call('POST', '/api/login', { body: { username: 'bob', password: 'user-pass-12345' } })).status === 401)
  const usersAfterDel = await opCall('GET', '/api/lg051222/users?page=1&page_size=50', cookieA)
  check('用户列表不再包含已删除 bob', usersAfterDel.json.total === 2 && !usersAfterDel.json.items.some((u) => u.username === 'bob'))
  const bobDetail = await opCall('GET', '/api/lg051222/users/bob', cookieA)
  check('已删除用户详情仍可审计查看且标记 deleted', bobDetail.status === 200 && bobDetail.json.user.deleted === true && bobDetail.json.user.disabled === true)
  const bobFlag = env.DB.raw.prepare('SELECT disabled, deleted_at FROM op_user_flags WHERE username = ?').get('bob')
  check('op_user_flags 记录 disabled=1 + deleted_at', bobFlag.disabled === 1 && Number(bobFlag.deleted_at) > 0)
  check('已删除用户记录仍在 td_accounts（软删）', !!env.DB.raw.prepare('SELECT username FROM td_accounts WHERE username = ?').get('bob'))
  const stats3 = await opCall('GET', '/api/lg051222/stats', cookieA)
  check('stats 用户总数 2、已删除 1', stats3.json.users_total === 2 && stats3.json.users_deleted === 1)
  const bobDevices = await opCall('GET', '/api/lg051222/devices?q=bob', cookieA)
  equal('设备列表排除已删除用户的设备', bobDevices.json.total, 0)

  // ----- 修改管理员密码 -----
  const pwWrongOld = await opCall('POST', '/api/lg051222/password', cookieA, { old_password: 'wrong-old-password', new_password: TEST_PASSWORD_2 })
  equal('改密旧密码错误 → 401 invalid old password', [pwWrongOld.status, pwWrongOld.json.error], [401, 'invalid old password'])
  const pwShort = await opCall('POST', '/api/lg051222/password', cookieA, { old_password: TEST_PASSWORD, new_password: 'short' })
  equal('改密新密码太短 → 400', pwShort.status, 400)
  const pwSame = await opCall('POST', '/api/lg051222/password', cookieA, { old_password: TEST_PASSWORD, new_password: TEST_PASSWORD })
  equal('改密新旧相同 → 400', pwSame.status, 400)
  const pwOk = await opCall('POST', '/api/lg051222/password', cookieA, { old_password: TEST_PASSWORD, new_password: TEST_PASSWORD_2 })
  check('改密成功 200', pwOk.status === 200 && pwOk.json.ok === true)
  const meBAfterPw = await call('GET', '/api/lg051222/me', { cookie: cookieB })
  equal('改密后其它会话失效（session B → 401）', meBAfterPw.status, 401)
  const meAAfterPw = await call('GET', '/api/lg051222/me', { cookie: cookieA })
  check('改密后当前会话保留（session A → 200）', meAAfterPw.status === 200)
  const oldPwNoTotp = await opCall('POST', '/api/lg051222/login', '', await withCaptcha({ password: TEST_PASSWORD }), { headers: { 'CF-Connecting-IP': '10.1.1.5' } })
  equal('改密后旧密码不再通过密码校验（不会返回 totp required）', [oldPwNoTotp.status, oldPwNoTotp.json.error], [401, 'invalid credentials'])
  const newPwNoTotp = await opCall('POST', '/api/lg051222/login', '', await withCaptcha({ password: TEST_PASSWORD_2 }), { headers: { 'CF-Connecting-IP': '10.1.1.6' } })
  check('改密后新密码通过密码校验（提示 totp required）', newPwNoTotp.status === 401 && newPwNoTotp.json.totp_required === true)
  resetLock()
  // 新密码 hash 本地复算
  const opRow2 = env.DB.raw.prepare('SELECT * FROM operator WHERE id = 1').get()
  const localHash2 = pbkdf2Sync(TEST_PASSWORD_2, Buffer.from(opRow2.password_salt, 'base64'), opRow2.iterations, 32, 'sha256').toString('base64')
  check('改密后库内 hash = PBKDF2(新密码, 新盐)', localHash2 === opRow2.password_hash && opRow2.password_salt !== opRow.password_salt)

  // ----- 审计日志 -----
  const audit = await opCall('GET', '/api/lg051222/audit?page=1&page_size=100', cookieA)
  check('audit 200 且有记录', audit.status === 200 && audit.json.total > 10 && audit.json.items.length > 0)
  const auditKeys = [...new Set(audit.json.items.flatMap((a) => Object.keys(a)))].sort()
  equal('audit 字段白名单', auditKeys, ['action', 'actor', 'created_at', 'detail', 'id', 'ip', 'target_id', 'target_type', 'ua'])
  const actions = new Set(env.DB.raw.prepare('SELECT DISTINCT action FROM op_audit_log').all().map((r) => r.action))
  for (const a of ['op.bootstrap', 'op.login.success', 'op.login.fail', 'op.bootstrap.fail', 'op.password.change', 'op.password.fail', 'user.disable', 'user.enable', 'user.reset_password', 'user.reset_totp', 'user.delete', 'device.delete', 'shortid.claim', 'shortid.rebind', 'shortid.unbind']) {
    check(`审计覆盖 ${a}`, actions.has(a))
  }
  const failedOnly = await opCall('GET', '/api/lg051222/audit?action=op.login.fail&page=1&page_size=100', cookieA)
  check('audit 按 action 前缀过滤', failedOnly.status === 200 && failedOnly.json.items.length > 0 && failedOnly.json.items.every((a) => a.action.startsWith('op.login.fail')))
  const userOps = await opCall('GET', '/api/lg051222/audit?action=user.&page=1&page_size=100', cookieA)
  check('audit action=user. 只返回用户操作', userOps.json.items.length >= 4 && userOps.json.items.every((a) => a.action.startsWith('user.')))
  const auditPage = await opCall('GET', '/api/lg051222/audit?page=2&page_size=5', cookieA)
  check('audit 分页 page=2&page_size=5', auditPage.json.items.length === 5 && auditPage.json.page === 2 && auditPage.json.total === audit.json.total)
  const auditAllText = JSON.stringify(env.DB.raw.prepare('SELECT * FROM op_audit_log').all())
  check('审计日志不含管理员密码/新密码/TOTP secret', !auditAllText.includes(TEST_PASSWORD) && !auditAllText.includes(TEST_PASSWORD_2) && !auditAllText.includes(TEST_TOTP_SECRET))
  check('审计日志不含用户临时密码', !auditAllText.includes(tempPassword))

  // ----- CORS 策略 -----
  const optAdmin = await call('OPTIONS', '/api/lg051222/login', { origin: 'https://evil.example' })
  check('管理接口 OPTIONS 不返回 CORS 允许头', optAdmin.headers.get('access-control-allow-origin') === null)
  const optShort = await call('OPTIONS', '/api/shortid/resolve', { origin: 'https://evil.example' })
  check('短 ID 接口 OPTIONS 不返回 CORS 允许头', optShort.headers.get('access-control-allow-origin') === null)
  const resolveWithOrigin = await call('GET', `/api/shortid/resolve?id=${shortId}`, { origin: 'https://evil.example' })
  check('短 ID 接口即使带 Origin 也不回显 ACAO', resolveWithOrigin.headers.get('access-control-allow-origin') === null)
  const healthCors = await call('GET', '/api/health', { origin: 'tauri://localhost' })
  check('既有接口 CORS 行为不变', healthCors.headers.get('access-control-allow-origin') === 'tauri://localhost')

  // ----- 登出 / 过期会话 -----
  const logout = await opCall('POST', '/api/lg051222/logout', cookieA, {})
  check('logout 200 且清 Cookie', logout.status === 200 && /Max-Age=0/.test(logout.setCookie))
  check('logout 后数据库会话已删除', env.DB.raw.prepare('SELECT COUNT(*) AS c FROM op_sessions').get().c === 0)
  const meAfterLogout = await call('GET', '/api/lg051222/me', { cookie: cookieA })
  equal('logout 后旧 Cookie → 401', meAfterLogout.status, 401)

  console.log('')
  if (failures === 0) console.log(`ALL PASS — ${checks} checks`)
  else console.log(`${failures} FAILED / ${checks} checks`)
  process.exitCode = failures === 0 ? 0 : 1
}

main().catch((err) => {
  console.error('TEST CRASH:', (err && err.stack) || String(err))
  process.exitCode = 1
})
