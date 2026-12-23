// 管理后台「不依赖认证器 App 的登录方式」本地冒烟测试。
//   node test/operator-recovery-smoke.mjs
//
// 覆盖：密码 + TOTP / 密码 + 一次性恢复码 / 恢复码二次使用 / 错误码计入失败次数 /
//      恢复码重新生成（旧码作废）/ 关闭二要素后仅密码登录 / 重新启用二要素。
// 用 node:sqlite 模拟 D1，不联网；测试凭据只属于本地 mock。

import { DatabaseSync } from 'node:sqlite'
import { createHmac, pbkdf2Sync } from 'node:crypto'
import { readFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import worker from '../src/index.js'
import { TEST_CAPTCHA_SECRET, createCaptchaHelpers } from './captcha-helper.mjs'

const here = dirname(fileURLToPath(import.meta.url))
const schema = readFileSync(join(here, '..', 'schema.sql'), 'utf8')
const migration = readFileSync(
  join(here, '..', 'migrations', '20261216_operator_recovery.sql'),
  'utf8',
)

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
  raw.exec(migration) // 迁移文件必须能在已有库上重复执行
  return { raw, prepare: (sql) => new D1Statement(raw, sql) }
}

const TEST_TOTP_SECRET = 'JBSWY3DPEHPK3PXPJBSWY3DPEHPK3PXP'
const TEST_BOOTSTRAP = 'local-test-bootstrap-token-not-a-real-secret-0123456789'
const TEST_PASSWORD = 'Local-Test-Operator-Pass-2026!'

const env = { DB: createD1(), OP_BOOTSTRAP: TEST_BOOTSTRAP, CAPTCHA_SECRET: TEST_CAPTCHA_SECRET }
const OP = { 'X-Requested-With': 'taildesk-operator' }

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
  check(name, JSON.stringify(actual) === JSON.stringify(expected), `actual=${JSON.stringify(actual)} expected=${JSON.stringify(expected)}`)
}

async function call(method, path, options = {}) {
  const headers = { ...(options.headers || {}) }
  if (options.cookie) headers.Cookie = `tdop=${options.cookie}`
  let body
  if (options.body !== undefined) {
    body = JSON.stringify(options.body)
    headers['content-type'] = 'application/json'
  }
  const request = new Request(`http://localhost${path}`, { method, headers, body })
  const response = await worker.fetch(request, env, {})
  const text = await response.text()
  let parsed = null
  try {
    parsed = JSON.parse(text)
  } catch {
    parsed = null
  }
  const setCookies = typeof response.headers.getSetCookie === 'function'
    ? response.headers.getSetCookie()
    : [response.headers.get('set-cookie')].filter(Boolean)
  return { status: response.status, headers: response.headers, json: parsed, text, setCookies }
}
const opCall = (method, path, cookie, body) => call(method, path, { headers: OP, cookie, body })
// 登录入口现在多一道图片验证码：每次尝试都自动配一张新验证码。
const { withCaptcha } = createCaptchaHelpers(opCall)
const opLogin = async (body) => opCall('POST', '/api/lg051222/login', '', await withCaptcha(body))
function cookieToken(res) {
  const m = /tdop=([^;]+)/.exec(res.setCookies.join('\n'))
  return m ? m[1] : ''
}

// 测试侧独立 TOTP 实现（Node crypto），与被测 Worker 的 WebCrypto 实现互验。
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
// 一定不匹配的 6 位码：把正确码的首位换掉。
function wrongTotp(secret) {
  const good = nodeTotp(secret)
  const first = good[0] === '9' ? '0' : String(Number(good[0]) + 1)
  return first + good.slice(1)
}

function operatorRow() {
  return env.DB.raw.prepare('SELECT * FROM operator WHERE id = 1').get()
}
function resetFailures() {
  env.DB.raw.prepare('UPDATE operator SET failed_attempts = 0, locked_until = 0 WHERE id = 1').run()
}
// 重置 TOTP 时间步，便于用同一个动态码反复登录（真实场景每 30 秒换一次）。
function resetTotpStep() {
  env.DB.raw.prepare('UPDATE operator SET totp_last_step = 0 WHERE id = 1').run()
}
// 恢复码哈希的参考实现（与 Worker 侧 hashPassword 同参数：PBKDF2-SHA256 100000、固定盐）。
function recoveryHash(clean) {
  const salt = Buffer.from('taildesk-operator-recovery-v1', 'utf8')
  return pbkdf2Sync(clean, salt, 100_000, 32, 'sha256').toString('base64')
}

async function main() {
  // ---------- 页面：登录页新增「使用恢复码」 ----------
  const page = await call('GET', '/lg051222')
  check('页面 200', page.status === 200)
  check('页面含「使用恢复码」切换', page.text.includes('使用恢复码'))
  check('页面含「一次性恢复码」文案', page.text.includes('一次性恢复码'))
  check('页面含二要素警告条', page.text.includes('twofa-banner') && page.text.includes('当前未启用二要素（动态码）'))
  check('页面含图片验证码控件', page.text.includes('login-captcha') && page.text.includes('refresh-captcha'))
  check('页面含重新生成恢复码按钮', page.text.includes('recovery-regenerate'))
  check('页面含 totp_local.py 提示', page.text.includes('totp_local.py'))
  check('页面仍无 admin 字样', !/admin/i.test(page.text))

  // ---------- bootstrap ----------
  const boot = await opCall('POST', '/api/lg051222/bootstrap', '', {
    token: TEST_BOOTSTRAP,
    password: TEST_PASSWORD,
    totp_secret: TEST_TOTP_SECRET,
  })
  equal('bootstrap 200', [boot.status, boot.json.ok], [200, true])

  // ---------- ① 密码 + TOTP ----------
  resetFailures()
  resetTotpStep()
  const loginTotp = await opLogin({
    password: TEST_PASSWORD,
    totp: nodeTotp(TEST_TOTP_SECRET),
  })
  equal('① 密码 + TOTP → 200', loginTotp.status, 200)
  check('① 返回 Set-Cookie', loginTotp.setCookies.join(';').includes('tdop='))
  check('① 不回显密码/secret', !loginTotp.text.includes(TEST_PASSWORD) && !loginTotp.text.includes(TEST_TOTP_SECRET))
  let cookie = cookieToken(loginTotp)
  check('① 拿到会话 Cookie', !!cookie)

  // ---------- /me 带 twofa_enabled ----------
  const me = await opCall('GET', '/api/lg051222/me', cookie)
  equal('me 200 且 twofa_enabled=true', [me.status, me.json.twofa_enabled], [200, true])
  equal('me 不含 totp_secret', Object.keys(me.json).sort(), ['twofa_enabled', 'username'])

  // ---------- 生成恢复码 ----------
  const regen = await opCall('POST', '/api/lg051222/recovery/regenerate', cookie, {})
  equal('regenerate 200', regen.status, 200)
  const codes = regen.json.codes || []
  equal('生成 10 个恢复码', codes.length, 10)
  check('恢复码格式 4-4 且大写', codes.every((c) => /^[A-Z2-9]{4}-[A-Z2-9]{4}$/.test(c)))
  check('恢复码互不相同', new Set(codes).size === 10)
  check('regenerate 只回白名单字段', JSON.stringify(Object.keys(regen.json).sort()) === JSON.stringify(['codes', 'count', 'created_at', 'ok']))

  const rows = env.DB.raw.prepare('SELECT code_hash, used_at FROM operator_recovery').all()
  equal('库里 10 行', rows.length, 10)
  const plainSet = new Set(codes.map((c) => c.replace('-', '')))
  const hashSet = new Set(rows.map((r) => r.code_hash))
  check('库里存的是哈希（与明文不同）', hashSet.size === 10 && ![...hashSet].some((h) => plainSet.has(h)))
  check('哈希可用参考实现复现', codes.every((c) => hashSet.has(recoveryHash(c.replace('-', '')))))
  check('新码 used_at 全为空', rows.every((r) => r.used_at === null))

  const status = await opCall('GET', '/api/lg051222/recovery', cookie)
  equal('recovery 状态 10/10 可用', [status.status, status.json.total, status.json.available], [200, 10, 10])
  equal('状态接口只回白名单字段', Object.keys(status.json).sort(), ['available', 'created_at', 'total'])

  // ---------- ② 密码 + 恢复码 ----------
  resetFailures()
  const usedCode = codes[0]
  const loginRecovery = await opLogin({
    password: TEST_PASSWORD,
    recovery: usedCode,
  })
  equal('② 密码 + 恢复码 → 200', loginRecovery.status, 200)
  check('② 不回显恢复码', !loginRecovery.text.includes(usedCode) && !loginRecovery.text.includes(usedCode.replace('-', '')))
  const usedRow = env.DB.raw.prepare('SELECT used_at FROM operator_recovery WHERE code_hash = ?').get(recoveryHash(usedCode.replace('-', '')))
  check('② 该恢复码已标记 used_at', !!usedRow && usedRow.used_at !== null)
  const auditRow = env.DB.raw.prepare("SELECT action, detail FROM op_audit_log WHERE action = 'login_recovery' ORDER BY id DESC").get()
  check('② 审计写入 login_recovery', !!auditRow)

  // 同一恢复码再用一次 → 401
  resetFailures()
  const reuse = await opLogin({
    password: TEST_PASSWORD,
    recovery: usedCode,
  })
  equal('② 同一恢复码第二次 → 401', [reuse.status, reuse.json.error], [401, 'invalid credentials'])
  equal('② 复用计入失败次数', operatorRow().failed_attempts, 1)

  // 大小写 / 无分隔符写法也可用
  resetFailures()
  const loose = await opLogin({
    password: TEST_PASSWORD,
    recovery: codes[1].replace('-', '').toLowerCase(),
  })
  equal('② 恢复码大小写/分隔符无关 → 200', loose.status, 200)

  // 随便一个不存在的恢复码 → 401
  resetFailures()
  const bogus = await opLogin({
    password: TEST_PASSWORD,
    recovery: 'ZZZZ-ZZZZ',
  })
  equal('② 无效恢复码 → 401', [bogus.status, bogus.json.error], [401, 'invalid credentials'])
  equal('② 无效恢复码计入失败次数', operatorRow().failed_attempts, 1)

  // ---------- ③ 密码 + 错误 TOTP ----------
  resetFailures()
  resetTotpStep()
  const badTotp = await opLogin({
    password: TEST_PASSWORD,
    totp: wrongTotp(TEST_TOTP_SECRET),
  })
  equal('③ 错误 TOTP → 401', [badTotp.status, badTotp.json.error], [401, 'invalid credentials'])
  equal('③ 失败次数 +1', operatorRow().failed_attempts, 1)

  // 只给密码不给第二要素 → 401 totp_required，且不计失败次数
  resetFailures()
  const noSecond = await opLogin({ password: TEST_PASSWORD })
  equal('③ 缺第二要素 → 401 totp_required', [noSecond.status, noSecond.json.totp_required, noSecond.json.recovery_allowed], [401, true, true])
  equal('③ 缺第二要素不计失败', operatorRow().failed_attempts, 0)

  // ---------- 重新生成恢复码：旧码作废 ----------
  resetFailures()
  const oldCode = codes[2]
  const regen2 = await opCall('POST', '/api/lg051222/recovery/regenerate', cookie, {})
  equal('再次 regenerate 200', regen2.status, 200)
  equal('库里仍是 10 行（旧的被删）', env.DB.raw.prepare('SELECT COUNT(*) AS n FROM operator_recovery').get().n, 10)
  const oldStill = await opLogin({ password: TEST_PASSWORD, recovery: oldCode })
  equal('旧恢复码已作废 → 401', oldStill.status, 401)
  resetFailures()
  const newOk = await opLogin({ password: TEST_PASSWORD, recovery: regen2.json.codes[3] })
  equal('新恢复码可用 → 200', newOk.status, 200)

  // ---------- 关闭二要素（兜底）----------
  resetFailures()
  resetTotpStep()
  const badDisable = await opCall('POST', '/api/lg051222/2fa/disable', cookie, {
    password: 'wrong-password-1234',
    code: nodeTotp(TEST_TOTP_SECRET),
  })
  equal('关闭二要素：密码错 → 401', [badDisable.status, badDisable.json.error], [401, 'invalid password'])

  resetFailures()
  resetTotpStep()
  const badSecond = await opCall('POST', '/api/lg051222/2fa/disable', cookie, {
    password: TEST_PASSWORD,
    code: wrongTotp(TEST_TOTP_SECRET),
  })
  equal('关闭二要素：第二要素错 → 401', [badSecond.status, badSecond.json.error], [401, 'invalid second factor'])

  resetFailures()
  resetTotpStep()
  const disable = await opCall('POST', '/api/lg051222/2fa/disable', cookie, {
    password: TEST_PASSWORD,
    code: nodeTotp(TEST_TOTP_SECRET),
  })
  equal('关闭二要素 → 200', [disable.status, disable.json.twofa_enabled], [200, false])
  equal('operator.totp_secret 已清空', operatorRow().totp_secret, '')
  check('审计写入 op.2fa.disable', !!env.DB.raw.prepare("SELECT id FROM op_audit_log WHERE action = 'op.2fa.disable'").get())

  resetFailures()
  const pwOnly = await opLogin({ password: TEST_PASSWORD })
  equal('二要素关闭后：仅密码 → 200', pwOnly.status, 200)
  const meOff = await opCall('GET', '/api/lg051222/me', cookieToken(pwOnly))
  equal('me 显示 twofa_enabled=false', [meOff.status, meOff.json.twofa_enabled], [200, false])
  const wrongPw = await opLogin({ password: 'nope-nope-nope-1234' })
  equal('二要素关闭后密码错仍 401', wrongPw.status, 401)

  // ---------- 重新启用二要素 ----------
  cookie = cookieToken(pwOnly)
  const setup = await opCall('POST', '/api/lg051222/2fa/setup', cookie, {})
  equal('2fa/setup 200', setup.status, 200)
  check('setup 返回 secret 与 otpauth URI', !!setup.json.secret && /^otpauth:\/\/totp\//.test(setup.json.uri || ''))
  equal('setup 只回白名单字段', Object.keys(setup.json).sort(), ['secret', 'uri'])
  equal('setup 不落库', operatorRow().totp_secret, '')

  const enableBad = await opCall('POST', '/api/lg051222/2fa/enable', cookie, {
    secret: setup.json.secret,
    code: wrongTotp(setup.json.secret),
  })
  equal('2fa/enable 错误码 → 400', [enableBad.status, enableBad.json.error], [400, 'invalid code'])

  const enable = await opCall('POST', '/api/lg051222/2fa/enable', cookie, {
    secret: setup.json.secret,
    code: nodeTotp(setup.json.secret),
  })
  equal('2fa/enable 正确码 → 200', [enable.status, enable.json.twofa_enabled], [200, true])
  equal('新 secret 已写入', operatorRow().totp_secret, setup.json.secret)

  resetFailures()
  const newSecretLogin = await opLogin({
    password: TEST_PASSWORD,
    // enable 已经把当前时间步记进 totp_last_step，同一时间步再登录会被判重放，这里取下一步。
    totp: nodeTotp(setup.json.secret, Date.now() + 30000),
  })
  equal('重新启用后 密码 + 新 TOTP → 200', newSecretLogin.status, 200)

  // ---------- 输出白名单抽查 ----------
  for (const [name, res] of [
    ['login', newSecretLogin],
    ['me', me],
    ['recovery status', status],
    ['2fa setup', setup],
  ]) {
    const text = res.text || ''
    check(`${name} 不含 password_hash/totp_secret/恢复码哈希`, !/password_hash|password_salt|totp_secret|code_hash/i.test(text))
  }

  console.log(`\n${checks - failures}/${checks} 通过`)
  if (failures > 0) process.exitCode = 1
}

main().catch((err) => {
  console.error('FATAL', err && err.stack ? err.stack : err)
  process.exitCode = 1
})
