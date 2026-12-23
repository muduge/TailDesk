// 线上验证脚本：node test/online-check.mjs --phase pre|main [--base https://taildesk.muduge.cc.cd]
//
// 凭据从 D:\taildesk\secrets\operator-credentials.txt 读取（仅本地使用，不写入仓库）。
// 输出只包含 PASS/FAIL 与状态码/计数，绝不打印密码、TOTP secret、Cookie 或 token。
// pre：匿名页面/接口 + 登录失败锁定测试（会把管理员锁定，随后需在 D1 清 failed_attempts/locked_until）。
// main：解锁后执行正确登录、全部管理接口、短 ID 全链路、改密错误密码 401、登出，并创建/删除临时测试用户。

import { readFileSync } from 'node:fs'
import { randomBytes } from 'node:crypto'
import { totpCode } from '../src/totp.js'
import { createCaptchaHelpers } from './captcha-helper.mjs'

const args = process.argv.slice(2)
function arg(name, def) {
  const i = args.indexOf('--' + name)
  return i >= 0 && args[i + 1] ? args[i + 1] : def
}
const phase = arg('phase', 'pre')
const base = arg('base', 'https://taildesk.muduge.cc.cd').replace(/\/+$/, '')
const credsPath = arg('creds', 'D:/taildesk/secrets/operator-credentials.txt')
const credsText = readFileSync(credsPath, 'utf8')
function credField(prefix) {
  const line = credsText.split(/\r?\n/).find((l) => l.startsWith(prefix))
  if (!line) throw new Error('missing credential field: ' + prefix)
  return line.slice(line.indexOf('：') + 1).trim()
}
const password = credField('密码：')
const totpSecret = credField('TOTP Secret')
// 图片验证码的令牌密钥：优先 --captcha-secret，其次环境变量 CAPTCHA_SECRET（与 wrangler secret 同一个值）。
const captchaSecret = arg('captcha-secret', process.env.CAPTCHA_SECRET || '')
if (!captchaSecret) throw new Error('缺少验证码密钥：请传 --captcha-secret 或设置环境变量 CAPTCHA_SECRET')
const captcha = createCaptchaHelpers(
  (method, path, cookie, body) =>
    req(method, path, { headers: { 'X-Requested-With': 'taildesk-operator' }, cookie, body }),
  captchaSecret,
)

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
  if (opts.token) headers.Authorization = 'Bearer ' + opts.token
  let body
  if (opts.body !== undefined) {
    headers['Content-Type'] = 'application/json'
    body = JSON.stringify(opts.body)
  }
  let res
  try {
    res = await fetch(base + path, { method, headers, body, signal: AbortSignal.timeout(20000), redirect: 'manual' })
  } catch (err) {
    const code = (err && err.cause && err.cause.code) || (err && err.name) || 'fetch error'
    return { status: 0, error: code, text: '', json: null, headers: new Headers(), setCookies: [] }
  }
  const text = await res.text()
  let json = null
  try { json = JSON.parse(text) } catch { json = null }
  const setCookies = typeof res.headers.getSetCookie === 'function' ? res.headers.getSetCookie() : []
  return { status: res.status, text, json, headers: res.headers, setCookies, error: '' }
}
function parseCookie(setCookies) {
  for (const sc of setCookies) {
    const m = /(?:^|,\s*)tdop=([^;]+)/.exec(sc)
    if (m) return m[1]
  }
  return ''
}
function findSetCookie(setCookies, prefix) {
  return setCookies.find((sc) => sc.startsWith(prefix)) || setCookies.join('\n')
}

async function phasePre() {
  // 匿名页面
  for (const p of ['/lg051222', '/lg051222/']) {
    const r = await req('GET', p)
    check(`GET ${p} → 200 text/html`, r.status === 200 && /text\/html/.test(r.headers.get('content-type') || '') && /charset=utf-8/i.test(r.headers.get('content-type') || ''), 'status=' + r.status)
    check(`${p} 安全响应头`, r.headers.get('cache-control') === 'no-store' && r.headers.get('x-robots-tag') === 'noindex, nofollow', 'cache=' + r.headers.get('cache-control') + ' robots=' + r.headers.get('x-robots-tag'))
    check(`${p} 页面内容与自包含`, r.text.includes('TailDesk 控制台') && !/admin/i.test(r.text) && !/<script[^>]+src=/i.test(r.text) && !/<link[^>]+rel=["']stylesheet/i.test(r.text), 'bytes=' + r.text.length)
  }
  const robots = await req('GET', '/robots.txt')
  check('GET /robots.txt → 200 且 Disallow /lg051222', robots.status === 200 && robots.text.includes('Disallow: /lg051222'), 'status=' + robots.status)
  const health = await req('GET', '/api/health')
  check('GET /api/health → 200', health.status === 200 && health.json && health.json.ok === true)

  // 未登录访问管理接口（写操作带 CSRF 头，避免先被 403 拦下）
  const anonymous = [
    ['GET', '/api/lg051222/me'], ['GET', '/api/lg051222/stats'], ['GET', '/api/lg051222/users'],
    ['GET', '/api/lg051222/devices'], ['GET', '/api/lg051222/audit'], ['GET', '/api/lg051222/releases'],
    ['GET', '/api/lg051222/shortids'], ['POST', '/api/lg051222/password'],
  ]
  for (const [method, path] of anonymous) {
    const r = await req(method, path, { headers: { 'X-Requested-With': 'taildesk-operator' }, body: method === 'POST' ? {} : undefined })
    check(`不带 Cookie ${method} ${path} → 401`, r.status === 401, 'status=' + r.status + (r.error ? ' err=' + r.error : ''))
  }
  const opt = await req('OPTIONS', '/api/lg051222/login', { headers: { Origin: 'https://evil.example' } })
  check('OPTIONS /api/lg051222/login 无 CORS 允许头', !opt.headers.get('access-control-allow-origin'), 'status=' + opt.status)

  const bootAgain = await req('POST', '/api/lg051222/bootstrap', { headers: { 'X-Requested-With': 'taildesk-operator' }, body: { token: 'x', password: 'whatever-password-123' } })
  check('bootstrap 不可重复使用（错 token → 403）', bootAgain.status === 403, 'status=' + bootAgain.status)

  // 登录失败 5 次锁定
  const statuses = []
  let lastJson = null
  for (let i = 1; i <= 5; i++) {
    const r = await req('POST', '/api/lg051222/login', { headers: { 'X-Requested-With': 'taildesk-operator' }, body: { password: 'wrong-password-for-lock-test', totp: await totpCode(totpSecret), ...(await captcha.pair()) } })
    statuses.push(r.status)
    lastJson = r.json
  }
  check('错误密码连续 5 次均返回 401', statuses.every((s) => s === 401), 'statuses=' + statuses.join(','))
  check('第 5 次失败带 locked 提示', !!(lastJson && lastJson.locked === true && lastJson.retry_after === 900), 'locked=' + (lastJson && lastJson.locked))
  const locked = await req('POST', '/api/lg051222/login', { headers: { 'X-Requested-With': 'taildesk-operator' }, body: { password, totp: await totpCode(totpSecret), ...(await captcha.pair()) } })
  check('锁定期间正确凭据也返回 429 locked', locked.status === 429 && locked.json && locked.json.error === 'locked', 'status=' + locked.status + ' retry_after=' + (locked.json && locked.json.retry_after))
  check('429 响应带 Retry-After', Number(locked.headers.get('retry-after')) > 0, 'retry-after=' + locked.headers.get('retry-after'))
}

async function phaseMain() {
  // 临时普通用户（验证普通用户 token 不能访问管理接口 + 短 ID 线上链路）
  const tmpUser = 'zzverify' + Date.now().toString(36)
  const tmpPass = 'Vf-' + randomBytes(12).toString('base64url')
  const reg = await req('POST', '/api/register', { body: { username: tmpUser, password: tmpPass } })
  check('临时普通用户注册 → 200', reg.status === 200 && reg.json && reg.json.ok === true, 'status=' + reg.status)
  const userLogin = await req('POST', '/api/login', { body: { username: tmpUser, password: tmpPass } })
  check('临时普通用户登录 → 200', userLogin.status === 200 && userLogin.json && !!userLogin.json.token, 'status=' + userLogin.status)
  const userToken = userLogin.json ? userLogin.json.token : ''
  for (const [method, path] of [['GET', '/api/lg051222/stats'], ['GET', '/api/lg051222/users'], ['POST', '/api/lg051222/users/someone/disable']]) {
    const r = await req(method, path, { token: userToken, headers: { 'X-Requested-With': 'taildesk-operator' }, body: method === 'POST' ? { confirm: true } : undefined })
    check(`普通用户 token ${method} ${path} → 401`, r.status === 401, 'status=' + r.status)
  }

  // 线上短 ID claim / resolve
  const address = 'tcverify' + Date.now().toString(36) + 'k'.repeat(30)
  const claim = await req('POST', '/api/shortid/claim', { token: userToken, body: { address, name: 'Online Verify Device', platform: 'windows' } })
  const shortId = claim.json && claim.json.short_id ? claim.json.short_id : ''
  check('线上短 ID claim → 200 且 9 位数字首位非 0', claim.status === 200 && /^[1-9]\d{8}$/.test(shortId) && claim.json.address === address, 'status=' + claim.status + ' short_id=' + shortId)
  const claim2 = await req('POST', '/api/shortid/claim', { token: userToken, body: { address, name: 'Online Verify Device', platform: 'windows' } })
  check('线上短 ID 重复 claim 幂等', claim2.status === 200 && claim2.json && claim2.json.short_id === shortId, 'status=' + claim2.status)
  const formatted = shortId ? shortId.slice(0, 3) + '-' + shortId.slice(3, 6) + ' ' + shortId.slice(6) : 'bad'
  const resolved = await req('GET', '/api/shortid/resolve?id=' + encodeURIComponent(formatted))
  check('线上公开 resolve（带连字符/空格）→ 200 字段正确', resolved.status === 200 && resolved.json && resolved.json.short_id === shortId && resolved.json.address === address && resolved.json.name === 'Online Verify Device' && resolved.json.platform === 'windows' && resolved.headers.get('cache-control') === 'public, max-age=60', 'status=' + resolved.status + ' cache=' + resolved.headers.get('cache-control'))
  check('线上 resolve 仅返回白名单字段', resolved.json && Object.keys(resolved.json).sort().join(',') === 'address,name,platform,short_id')
  const badResolve = await req('GET', '/api/shortid/resolve?id=12ab')
  check('线上 resolve 非法 id → 400 bad id', badResolve.status === 400 && badResolve.json && badResolve.json.error === 'bad id', 'status=' + badResolve.status)
  const missingResolve = await req('GET', '/api/shortid/resolve?id=000000000')
  check('线上 resolve 不存在 id → 404 not found', missingResolve.status === 404 && missingResolve.json && missingResolve.json.error === 'not found', 'status=' + missingResolve.status)

  // 管理员正确登录
  const code = await totpCode(totpSecret)
  const login = await req('POST', '/api/lg051222/login', { headers: { 'X-Requested-With': 'taildesk-operator' }, body: { password, totp: code, ...(await captcha.pair()) } })
  check('正确密码 + TOTP 登录 → 200 {ok:true}', login.status === 200 && login.json && login.json.ok === true && login.json.username === 'lg051222', 'status=' + login.status + (login.error ? ' err=' + login.error : ''))
  const cookie = parseCookie(login.setCookies)
  const sc = findSetCookie(login.setCookies, 'tdop=')
  check('登录 Set-Cookie 含 tdop / HttpOnly / Secure / SameSite=Strict / Max-Age=7200', !!cookie && /HttpOnly/i.test(sc) && /Secure/i.test(sc) && /SameSite=Strict/i.test(sc) && /Path=\//.test(sc) && /Max-Age=7200/.test(sc), 'status=' + login.status)
  if (!cookie) {
    console.log('没有拿到管理员 Cookie，后续管理接口检查跳过（请检查登录失败原因 / 是否仍处于锁定）。')
    return
  }

  const me = await req('GET', '/api/lg051222/me', { cookie })
  check('带 Cookie GET /me → 200 {username:lg051222}', me.status === 200 && me.json && me.json.username === 'lg051222', 'status=' + me.status)

  const stats = await req('GET', '/api/lg051222/stats', { cookie })
  check('带 Cookie GET /stats → 200', stats.status === 200 && stats.json && typeof stats.json.users_total === 'number' && typeof stats.json.devices_total === 'number' && typeof stats.json.devices_online === 'number' && typeof stats.json.today_registrations === 'number', 'status=' + stats.status + ' users=' + (stats.json && stats.json.users_total) + ' devices=' + (stats.json && stats.json.devices_total) + ' online=' + (stats.json && stats.json.devices_online))
  check('stats.releases 含四平台键', !!(stats.json && stats.json.releases && ['windows', 'android', 'linux', 'macos'].every((p) => p in stats.json.releases)), 'keys=' + Object.keys((stats.json && stats.json.releases) || {}).join(','))

  const users = await req('GET', '/api/lg051222/users?page=1&page_size=5', { cookie })
  check('带 Cookie GET /users → 200 分页', users.status === 200 && users.json && Array.isArray(users.json.items) && typeof users.json.total === 'number', 'status=' + users.status + ' total=' + (users.json && users.json.total))
  const searchUser = await req('GET', '/api/lg051222/users?q=' + encodeURIComponent(tmpUser), { cookie })
  check('GET /users?q=临时用户 → 命中 1 条', searchUser.status === 200 && searchUser.json && searchUser.json.total === 1 && searchUser.json.items[0].username === tmpUser, 'status=' + searchUser.status)
  const userDetail = await req('GET', '/api/lg051222/users/' + encodeURIComponent(tmpUser), { cookie })
  check('GET /users/:id → 200 且含 devices', userDetail.status === 200 && userDetail.json && userDetail.json.user && Array.isArray(userDetail.json.devices), 'status=' + userDetail.status)
  const usersText = JSON.stringify(users.json) + JSON.stringify(userDetail.json)
  check('用户接口无 password/salt/totp_secret/hash 字段', !/password_hash|password_salt|totp_secret|"hash"|"salt"/.test(usersText))

  const devices = await req('GET', '/api/lg051222/devices?page=1&page_size=5', { cookie })
  check('带 Cookie GET /devices → 200', devices.status === 200 && devices.json && Array.isArray(devices.json.items), 'status=' + devices.status + ' total=' + (devices.json && devices.json.total))
  const audit = await req('GET', '/api/lg051222/audit?page=1&page_size=10', { cookie })
  check('带 Cookie GET /audit → 200', audit.status === 200 && audit.json && Array.isArray(audit.json.items) && audit.json.total > 0, 'status=' + audit.status + ' total=' + (audit.json && audit.json.total))
  const auditText = JSON.stringify(audit.json)
  check('audit 输出不含密码/TOTP secret/token', !auditText.includes(password) && !auditText.includes(totpSecret))
  const releases = await req('GET', '/api/lg051222/releases', { cookie })
  check('带 Cookie GET /releases → 200 含四平台', releases.status === 200 && releases.json && releases.json.platforms && ['windows', 'android', 'linux', 'macos'].every((p) => p in releases.json.platforms), 'status=' + releases.status)
  const shortList = await req('GET', '/api/lg051222/shortids?q=' + encodeURIComponent(shortId), { cookie })
  check('带 Cookie GET /shortids?q=short_id → 200 命中', shortList.status === 200 && shortList.json && shortList.json.total === 1 && shortList.json.items[0].address === address, 'status=' + shortList.status)
  const adminResolve = await req('GET', '/api/lg051222/shortids/resolve?address=' + encodeURIComponent(address), { cookie })
  check('带 Cookie GET /shortids/resolve?address= → 200', adminResolve.status === 200 && adminResolve.json && adminResolve.json.item && adminResolve.json.item.short_id === shortId, 'status=' + adminResolve.status)

  // 管理操作：禁用/启用/解绑短 ID/删除临时用户
  const disable = await req('POST', '/api/lg051222/users/' + encodeURIComponent(tmpUser) + '/disable', { cookie, headers: { 'X-Requested-With': 'taildesk-operator' }, body: { confirm: true } })
  check('POST /users/:id/disable → 200', disable.status === 200 && disable.json && disable.json.disabled === true, 'status=' + disable.status)
  const userMeDisabled = await req('GET', '/api/me', { token: userToken })
  check('被禁用用户旧 token 失效', userMeDisabled.status === 401, 'status=' + userMeDisabled.status)
  const enable = await req('POST', '/api/lg051222/users/' + encodeURIComponent(tmpUser) + '/enable', { cookie, headers: { 'X-Requested-With': 'taildesk-operator' }, body: { confirm: true } })
  check('POST /users/:id/enable → 200', enable.status === 200 && enable.json && enable.json.disabled === false, 'status=' + enable.status)
  const userRelogin = await req('POST', '/api/login', { body: { username: tmpUser, password: tmpPass } })
  check('启用后临时用户可重新登录', userRelogin.status === 200, 'status=' + userRelogin.status)

  const unbind = await req('DELETE', '/api/lg051222/shortids/' + shortId, { cookie, headers: { 'X-Requested-With': 'taildesk-operator' }, body: { confirm: true } })
  check('DELETE /shortids/:short_id → 200', unbind.status === 200 && unbind.json && unbind.json.ok === true, 'status=' + unbind.status)
  const resolvedAfter = await req('GET', '/api/shortid/resolve?id=' + shortId)
  check('解绑后公开 resolve → 404', resolvedAfter.status === 404, 'status=' + resolvedAfter.status)

  const delUser = await req('DELETE', '/api/lg051222/users/' + encodeURIComponent(tmpUser), { cookie, headers: { 'X-Requested-With': 'taildesk-operator' }, body: { confirm: true } })
  check('DELETE /users/:id 软删临时用户 → 200', delUser.status === 200 && delUser.json && delUser.json.deleted === true && delUser.json.soft === true, 'status=' + delUser.status)
  const userLoginDeleted = await req('POST', '/api/login', { body: { username: tmpUser, password: tmpPass } })
  check('软删后临时用户无法登录', userLoginDeleted.status === 401, 'status=' + userLoginDeleted.status)

  const badOldPw = await req('POST', '/api/lg051222/password', { cookie, headers: { 'X-Requested-With': 'taildesk-operator' }, body: { old_password: 'wrong-old-password', new_password: 'Another-New-Pass-2026!' } })
  check('改密旧密码错误 → 401 且未影响当前会话', badOldPw.status === 401 && badOldPw.json && badOldPw.json.error === 'invalid old password', 'status=' + badOldPw.status)
  const meStill = await req('GET', '/api/lg051222/me', { cookie })
  check('改密失败后当前会话仍有效', meStill.status === 200, 'status=' + meStill.status)

  const logout = await req('POST', '/api/lg051222/logout', { cookie, headers: { 'X-Requested-With': 'taildesk-operator' } })
  const logoutCookie = findSetCookie(logout.setCookies, 'tdop=')
  check('POST /logout → 200 且清 Cookie（Max-Age=0）', logout.status === 200 && /Max-Age=0/.test(logoutCookie), 'status=' + logout.status)
  const meAfter = await req('GET', '/api/lg051222/me', { cookie })
  check('登出后旧 Cookie → 401', meAfter.status === 401, 'status=' + meAfter.status)

  console.log('TMP_USER=' + tmpUser)
}

async function run() {
  if (phase === 'pre') await phasePre()
  else if (phase === 'main') await phaseMain()
  else throw new Error('unknown --phase: ' + phase)
  console.log('')
  console.log((failures === 0 ? 'ALL PASS' : failures + ' FAILED') + ' — ' + checks + ' checks (phase=' + phase + ', base=' + base + ')')
  process.exitCode = failures === 0 ? 0 : 1
}
run().catch((err) => {
  console.error('ONLINE CHECK CRASH:', (err && err.stack) || String(err))
  process.exitCode = 1
})
