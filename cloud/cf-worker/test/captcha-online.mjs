// 线上图片验证码验证：node test/captcha-online.mjs --phase main|lock [--base https://taildesk.muduge.cc.cd]
//
// 用本机保存的 CAPTCHA_SECRET 解开令牌拿答案（等价于“知道密钥的维护者”），
// 因此不需要在生产代码里留任何 debug 后门。输出不含密码/密钥/Cookie。
//
// main：验证码接口 + 正确登录 + /me + 4 类失败（验证码错/密码错/过期/篡改）
// lock：连续 5 次验证码错 → 锁定；锁定期间正确凭据也 429（跑完记得清 failed_attempts）

import { readFileSync } from 'node:fs'
import { createCaptchaHelpers } from './captcha-helper.mjs'

const args = process.argv.slice(2)
function arg(name, def) {
  const i = args.indexOf('--' + name)
  return i >= 0 && args[i + 1] ? args[i + 1] : def
}
const phase = arg('phase', 'main')
const base = arg('base', 'https://taildesk.muduge.cc.cd').replace(/\/+$/, '')
const credsPath = arg('creds', 'D:/taildesk/secrets/operator-credentials.txt')
const secretPath = arg('secret-file', 'D:/taildesk/secrets/captcha-secret.txt')

const credsText = readFileSync(credsPath, 'utf8')
function credField(prefix) {
  const line = credsText.split(/\r?\n/).find((l) => l.startsWith(prefix))
  if (!line) throw new Error('missing credential field: ' + prefix)
  return line.slice(line.indexOf('：') + 1).trim()
}
const password = credField('密码：')
const captchaSecret = readFileSync(secretPath, 'utf8').trim()

let checks = 0
let failures = 0
function check(name, cond, detail = '') {
  checks++
  if (cond) console.log('PASS  ' + name + (detail ? ' — ' + detail : ''))
  else {
    failures++
    console.log('FAIL  ' + name + (detail ? ' — ' + detail : ''))
  }
}

async function req(method, path, opts = {}) {
  const headers = { ...(opts.headers || {}) }
  if (opts.cookie) headers.Cookie = 'tdop=' + opts.cookie
  let body
  if (opts.body !== undefined) {
    body = JSON.stringify(opts.body)
    headers['content-type'] = 'application/json'
  }
  const res = await fetch(base + path, { method, headers, body })
  const text = await res.text()
  let json = null
  try {
    json = JSON.parse(text)
  } catch {
    json = null
  }
  const setCookies = typeof res.headers.getSetCookie === 'function' ? res.headers.getSetCookie() : []
  return { status: res.status, headers: res.headers, json, text, setCookies }
}

const CSRF = { 'X-Requested-With': 'taildesk-operator' }
const captcha = createCaptchaHelpers(
  (method, path, cookie, body) => req(method, path, { headers: CSRF, cookie, body }),
  captchaSecret,
)

function login(body) {
  return req('POST', '/api/lg051222/login', { headers: CSRF, body })
}
function parseCookie(setCookies) {
  const raw = (setCookies || []).join('\n')
  const m = /tdop=([^;]+)/.exec(raw)
  return m ? m[1] : ''
}

async function phaseMain() {
  // ① 验证码接口
  const cap = await req('GET', '/api/lg051222/captcha')
  check('GET /api/lg051222/captcha → 200', cap.status === 200, 'status=' + cap.status)
  const image = (cap.json && cap.json.image) || ''
  const b64 = image.startsWith('data:image/png;base64,') ? image.slice('data:image/png;base64,'.length) : ''
  const bytes = b64 ? Buffer.from(b64, 'base64') : Buffer.alloc(0)
  check('返回 PNG data URL', !!b64, 'len=' + image.length)
  check('PNG magic bytes = 89 50 4E 47', bytes.subarray(0, 4).toString('hex') === '89504e47', bytes.subarray(0, 4).toString('hex'))
  check('PNG 尺寸 160×56（IHDR）', bytes.length > 24 && bytes.readUInt32BE(16) === 160 && bytes.readUInt32BE(20) === 56)
  check('响应头 Cache-Control: no-store', (cap.headers.get('cache-control') || '').includes('no-store'), cap.headers.get('cache-control') || '')
  check('返回 token', typeof cap.json.token === 'string' && cap.json.token.length > 40)
  check('token 里看不到答案明文（已加密）', !cap.json.token.includes(await captcha.decrypt(cap.json.token)))
  check('二要素已关闭（twofa_enabled=false）', cap.json.twofa_enabled === false, String(cap.json.twofa_enabled))
  check('声明 3 分钟过期', cap.json.expires_in === 180, String(cap.json.expires_in))

  // ② 正确密码 + 正确验证码 → 200 + Set-Cookie
  const okPair = await captcha.pair()
  const ok = await login({ password, captcha: okPair.captcha, captcha_token: okPair.captcha_token })
  check('密码 + 正确验证码 → 200', ok.status === 200 && ok.json && ok.json.ok === true, 'status=' + ok.status)
  const cookie = parseCookie(ok.setCookies)
  check('登录返回 tdop Cookie（HttpOnly/Secure/SameSite=Strict）',
    !!cookie && /HttpOnly/i.test(ok.setCookies.join('\n')) && /Secure/i.test(ok.setCookies.join('\n')) && /SameSite=Strict/i.test(ok.setCookies.join('\n')))
  check('登录响应不回显密码/验证码答案', !ok.text.includes(password) && !ok.text.includes(okPair.captcha))

  // ③ /me：二要素关闭
  const me = await req('GET', '/api/lg051222/me', { cookie })
  check('GET /me → twofa_enabled=false', me.status === 200 && me.json && me.json.twofa_enabled === false, 'status=' + me.status + ' twofa=' + (me.json && me.json.twofa_enabled))
  check('/me 只回白名单字段', me.json && Object.keys(me.json).sort().join(',') === 'twofa_enabled,username', me.json ? Object.keys(me.json).sort().join(',') : '')

  // ④ 失败用例（各计 1 次失败，main 阶段结束前共 4 次，不会触发锁定）
  const wrongCaptchaPair = await captcha.pair()
  const wrongCaptcha = await login({ password, captcha: 'ZZZZZ', captcha_token: wrongCaptchaPair.captcha_token })
  check('验证码错 → 401 {error:captcha}', wrongCaptcha.status === 401 && wrongCaptcha.json && wrongCaptcha.json.error === 'captcha', 'status=' + wrongCaptcha.status + ' err=' + (wrongCaptcha.json && wrongCaptcha.json.error))

  const wrongPwPair = await captcha.pair()
  const wrongPw = await login({ password: 'definitely-wrong-password-123', captcha: wrongPwPair.captcha, captcha_token: wrongPwPair.captcha_token })
  check('密码错（验证码对）→ 401 invalid credentials', wrongPw.status === 401 && wrongPw.json && wrongPw.json.error === 'invalid credentials', 'status=' + wrongPw.status + ' err=' + (wrongPw.json && wrongPw.json.error))

  const expiredToken = await captcha.makeToken('ABCDE', Date.now() - 1000)
  const expired = await login({ password, captcha: 'ABCDE', captcha_token: expiredToken })
  check('过期 token → 401 {error:captcha_expired}', expired.status === 401 && expired.json && expired.json.error === 'captcha_expired', 'status=' + expired.status + ' err=' + (expired.json && expired.json.error))

  const tamperedToken = await captcha.makeToken('ABCDE', Date.now() + 60_000)
  const tampered = await login({ password, captcha: 'ABCDE', captcha_token: tamperedToken.slice(0, -2) + 'zz' })
  check('篡改 token → 401 {error:captcha}', tampered.status === 401 && tampered.json && tampered.json.error === 'captcha', 'status=' + tampered.status + ' err=' + (tampered.json && tampered.json.error))

  // ⑤ 页面壳：登录页确实带验证码控件
  const page = await req('GET', '/lg051222')
  check('登录页含验证码图片/刷新按钮', page.text.includes('login-captcha') && page.text.includes('refresh-captcha'))
  check('登录页不含二要素输入（关闭时隐藏）', page.text.includes('login-second-field') && page.text.includes('hidden'))
}

async function phaseLock() {
  const statuses = []
  let last = null
  for (let i = 1; i <= 5; i++) {
    const pair = await captcha.pair()
    const r = await login({ password, captcha: 'ZZZZZ', captcha_token: pair.captcha_token })
    statuses.push(r.status + '/' + (r.json && r.json.error))
    last = r
    check(`第 ${i} 次验证码错 → 401 captcha`, r.status === 401 && r.json.error === 'captcha', statuses[i - 1])
  }
  check('第 5 次失败带 locked 提示', !!(last.json && last.json.locked === true && last.json.retry_after === 900), 'locked=' + (last.json && last.json.locked))
  const blocked = await login({ password, captcha: 'ABCDE', captcha_token: await captcha.makeToken('ABCDE', Date.now() + 60_000) })
  check('锁定期间正确凭据也 429 locked', blocked.status === 429 && blocked.json && blocked.json.error === 'locked', 'status=' + blocked.status)
  check('429 带 Retry-After', Number(blocked.headers.get('retry-after')) > 0, 'retry-after=' + blocked.headers.get('retry-after'))
}

const run = phase === 'lock' ? phaseLock : phaseMain
run()
  .then(() => {
    console.log(`\n${checks - failures}/${checks} 通过`)
    if (failures > 0) process.exitCode = 1
  })
  .catch((err) => {
    console.error('FATAL', err && err.stack ? err.stack : err)
    process.exitCode = 1
  })
