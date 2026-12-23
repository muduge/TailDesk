// TailDesk 管理后台 API（隐藏路径前缀 /api/lg051222/，单管理员 + HttpOnly Cookie 会话）。
//
// 设计要点：
//   * 管理员固定 username = lg051222，operator 表只允许一行 id=1。
//   * 密码：PBKDF2-SHA256 100000 次（Workers WebCrypto 上限），16 字节随机盐；
//     哈希/盐格式与普通账号 td_accounts 保持一致（base64）。
//   * 双因素：RFC 6238 TOTP（totp.js），登录时校验密码 + 6 位动态码；
//     totp_last_step 防止同一时间步的验证码被重放。
//   * 会话：32 字节随机 token，只把 SHA-256(token) 存 op_sessions；Cookie
//     tdop=...; Path=/; HttpOnly; Secure; SameSite=Strict; Max-Age=7200。
//     2 小时有效，活跃时滑动续期（距上次续期 >= 30 分钟才更新，省 D1 写入）。
//   * 图片验证码：登录第一道关卡（captcha.js 生成 PNG + AES-GCM 加密令牌，3 分钟过期），
//     无状态、不写 D1；验证码错/过期同样计入失败次数。
//   * 失败锁定：连续 5 次（验证码错 / 密码错 / 动态码错 / 重放）锁 15 分钟，存 operator 行。
//   * 二要素备选：一次性恢复码（operator_recovery 只存 PBKDF2 哈希，用后置 used_at），
//     不需要任何认证器 App；totp_secret 为空表示二要素已关闭，此时登录只校验密码。
//   * 所有响应 no-store + noindex；除 login / bootstrap 外全部要求 Cookie 会话；
//     所有写操作校验 X-Requested-With: taildesk-operator 或同源 Origin/Referer。
//   * 输出全部白名单字段，绝不返回 password_hash / salt / totp_secret / token。

import {
  HttpError,
  json,
  readJsonBody,
  base64ToBytes,
  bytesToBase64,
  bytesToBase64Url,
  timingSafeEqual,
  sha256Hex,
  hashPassword,
  newToken,
  PBKDF2_ITERATIONS,
  SALT_BYTES,
} from './auth.js'
import { base32Decode, buildOtpauthUri, generateTotpSecret, matchTotpStep } from './totp.js'
import { clientIp, rateLimit } from './ratelimit.js'
import { PLATFORMS, listLatestReleases } from './releases.js'
import { normalizeAddress, normalizeShortId } from './shortid.js'
import { CAPTCHA_TTL_MS, generateCaptcha, verifyCaptcha } from './captcha.js'

const OP_USERNAME = 'lg051222'
const SESSION_TTL_MS = 2 * 60 * 60 * 1000
const RENEW_AFTER_MS = 30 * 60 * 1000
const LOCK_THRESHOLD = 5
const LOCK_MS = 15 * 60 * 1000
const COOKIE_NAME = 'tdop'
const COOKIE_MAX_AGE = 7200
const CSRF_HEADER_VALUE = 'taildesk-operator'
const PASSWORD_MIN = 12
const PASSWORD_MAX = 256
const BOOTSTRAP_PASSWORD_MIN = 16
// 验证码失败计数用的审计动作（与密码/动态码失败区分，便于事后统计爆破量）。
const CAPTCHA_AUDIT_FAIL = 'op.login.fail'
// 一次性恢复码：8 位（4-4 分组显示），字母表剔除容易看错的 I / O / 0 / 1。
// 明文只在生成时返回一次（并另存到本机凭据文件），库里只存 PBKDF2 哈希。
const RECOVERY_CODE_COUNT = 10
const RECOVERY_CODE_LEN = 8
const RECOVERY_CODE_ALPHABET = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789'
// 固定盐（领域分隔用，不是机密）：恢复码可以据此直接算出哈希查表，不必逐行比对。
const RECOVERY_HASH_SALT = 'taildesk-operator-recovery-v1'
// 与客户端 isDeviceOnline 的 120 秒窗口保持一致（见客户端 cloud API 注释）。
const ONLINE_WINDOW_MS = 120_000
const encoder = new TextEncoder()
const decoder = new TextDecoder()

// ---------------------------------------------------------------------------
// 小工具
// ---------------------------------------------------------------------------

function pathOf(url) {
  const p = url.pathname
  if (p.length > 1 && p.endsWith('/')) return p.replace(/\/+$/, '') || '/'
  return p
}

function safeDecode(raw) {
  try {
    return decodeURIComponent(raw)
  } catch {
    return null
  }
}

function clientIpOf(request) {
  return clientIp(request)
}

function userAgentOf(request) {
  return String(request.headers.get('User-Agent') || '').slice(0, 256)
}

function intParam(raw, def, min, max) {
  const n = Number.parseInt(String(raw ?? ''), 10)
  if (!Number.isFinite(n)) return def
  return Math.min(max, Math.max(min, n))
}

function escapeLike(text) {
  return String(text).replace(/[\\%_]/g, '\\$&')
}

function cookieHeader(token) {
  return `${COOKIE_NAME}=${token}; Path=/; HttpOnly; Secure; SameSite=Strict; Max-Age=${COOKIE_MAX_AGE}`
}

function clearCookieHeader() {
  return `${COOKIE_NAME}=; Path=/; HttpOnly; Secure; SameSite=Strict; Max-Age=0`
}

function parseCookies(request) {
  const header = request.headers.get('Cookie') || ''
  const out = {}
  for (const part of header.split(';')) {
    const idx = part.indexOf('=')
    if (idx <= 0) continue
    const name = part.slice(0, idx).trim()
    let value = part.slice(idx + 1).trim()
    if (value.startsWith('"') && value.endsWith('"')) value = value.slice(1, -1)
    try {
      value = decodeURIComponent(value)
    } catch {
      // 保留原值
    }
    if (name) out[name] = value
  }
  return out
}

// 统一的管理后台响应头：no-store、noindex、nosniff；auth.renew 时续期 Cookie。
function opJson(auth, data, status = 200, extraHeaders = {}) {
  const res = json(data, status)
  res.headers.set('X-Robots-Tag', 'noindex, nofollow')
  res.headers.set('X-Content-Type-Options', 'nosniff')
  res.headers.set('Referrer-Policy', 'no-referrer')
  for (const [k, v] of Object.entries(extraHeaders || {})) res.headers.set(k, v)
  if (auth && auth.renew && auth.token) res.headers.append('Set-Cookie', cookieHeader(auth.token))
  return res
}

async function audit(env, request, { actor, action, targetType = '', targetId = '', detail = '', ip, ua }) {
  try {
    await env.DB.prepare(
      `INSERT INTO op_audit_log (actor, action, target_type, target_id, detail, ip, ua, created_at)
       VALUES (?, ?, ?, ?, ?, ?, ?, ?)`,
    )
      .bind(
        String(actor || ''),
        String(action || ''),
        String(targetType || ''),
        String(targetId || '').slice(0, 256),
        typeof detail === 'string' ? detail : JSON.stringify(detail),
        ip ?? clientIpOf(request),
        ua ?? userAgentOf(request),
        Date.now(),
      )
      .run()
  } catch (err) {
    // 审计失败不阻断主流程，但要在日志里留痕。
    console.error('[taildesk-cloud] operator audit failed:', (err && err.message) || String(err))
  }
}

// 写操作 CSRF 校验：自定义头 X-Requested-With（前端 fetch 带）或同源 Origin / Referer。
function isSameSiteWrite(request, url) {
  if (request.headers.get('X-Requested-With') === CSRF_HEADER_VALUE) return true
  const origin = request.headers.get('Origin')
  if (origin) {
    try {
      return new URL(origin).host === url.host
    } catch {
      return false
    }
  }
  const referer = request.headers.get('Referer')
  if (referer) {
    try {
      return new URL(referer).host === url.host
    } catch {
      return false
    }
  }
  return false
}

// ---------------------------------------------------------------------------
// 管理员会话
// ---------------------------------------------------------------------------

async function requireOperator(request, db) {
  const cookies = parseCookies(request)
  const token = cookies[COOKIE_NAME]
  if (!token || token.length < 20 || token.length > 200) return null
  const tokenHash = await sha256Hex(token)
  const row = await db
    .prepare('SELECT username, expires_at, last_seen_at FROM op_sessions WHERE token_hash = ?')
    .bind(tokenHash)
    .first()
  if (!row) return null
  const now = Date.now()
  if (Number(row.expires_at) <= now) {
    await db.prepare('DELETE FROM op_sessions WHERE token_hash = ?').bind(tokenHash).run()
    return null
  }
  let renew = false
  if (now - Number(row.last_seen_at || 0) >= RENEW_AFTER_MS) {
    const expiresAt = now + SESSION_TTL_MS
    await db
      .prepare('UPDATE op_sessions SET expires_at = ?, last_seen_at = ? WHERE token_hash = ?')
      .bind(expiresAt, now, tokenHash)
      .run()
    renew = true
  }
  return { username: row.username, tokenHash, token, renew }
}

// ---------------------------------------------------------------------------
// 登录 / 登出 / bootstrap / me / 改密
// ---------------------------------------------------------------------------

// ---------------------------------------------------------------------------
// 一次性恢复码（备用二要素：不需要任何认证器 App）
//
//   * 码形如 7F2K-9QX4（8 位，字母表去掉 I/O/0/1），大小写与分隔符都无所谓。
//   * 库里只存 PBKDF2-SHA256 哈希（与密码同一套 hashPassword，固定盐便于直接查表），
//     明文只在生成接口的响应里出现一次。
//   * 一次性：校验通过时原子地把 used_at 置位（used_at IS NULL 才更新），同一个码用不了第二次。
// ---------------------------------------------------------------------------

// 归一化：去分隔符、转大写；长度或字母表不对返回 ''。
function normalizeRecoveryCode(raw) {
  if (typeof raw !== 'string') return ''
  const clean = raw.toUpperCase().replace(/[^0-9A-Z]/g, '')
  if (clean.length !== RECOVERY_CODE_LEN) return ''
  for (const ch of clean) {
    if (RECOVERY_CODE_ALPHABET.indexOf(ch) === -1) return ''
  }
  return clean
}

function formatRecoveryCode(clean) {
  return `${clean.slice(0, 4)}-${clean.slice(4)}`
}

// 用 CSPRNG 取字符；超过 256 的尾部余数丢弃，避免取模偏差。
function randomRecoveryCode() {
  const limit = 256 - (256 % RECOVERY_CODE_ALPHABET.length)
  let out = ''
  const buf = new Uint8Array(RECOVERY_CODE_LEN * 2)
  while (out.length < RECOVERY_CODE_LEN) {
    crypto.getRandomValues(buf)
    for (const b of buf) {
      if (b >= limit) continue
      out += RECOVERY_CODE_ALPHABET[b % RECOVERY_CODE_ALPHABET.length]
      if (out.length === RECOVERY_CODE_LEN) break
    }
  }
  return out
}

async function hashRecoveryCode(clean) {
  return hashPassword(clean, encoder.encode(RECOVERY_HASH_SALT), PBKDF2_ITERATIONS)
}

// 校验并消费一个恢复码：成功（且是第一次使用）返回 true。
async function consumeRecoveryCode(env, raw, now) {
  const clean = normalizeRecoveryCode(raw)
  if (!clean) return false
  const hash = await hashRecoveryCode(clean)
  const result = await env.DB.prepare(
    'UPDATE operator_recovery SET used_at = ? WHERE code_hash = ? AND used_at IS NULL',
  )
    .bind(now, hash)
    .run()
  return Number(result?.meta?.changes || 0) === 1
}

// 重新生成 10 个恢复码：先删掉全部旧记录（旧码立即作废），再写入新哈希。
// 返回明文数组——调用方只应把它放进一次性响应，绝不落库。
async function regenerateRecoveryCodes(env, now) {
  const items = []
  const seen = new Set()
  while (items.length < RECOVERY_CODE_COUNT) {
    const clean = randomRecoveryCode()
    const hash = await hashRecoveryCode(clean)
    if (seen.has(hash)) continue
    seen.add(hash)
    items.push({ clean, hash })
  }
  await env.DB.prepare('DELETE FROM operator_recovery').run()
  for (const item of items) {
    await env.DB.prepare(
      'INSERT INTO operator_recovery (code_hash, used_at, created_at) VALUES (?, NULL, ?)',
    )
      .bind(item.hash, now)
      .run()
  }
  return items.map((item) => formatRecoveryCode(item.clean))
}

// GET /api/lg051222/captcha（公开）→ { token, image, mime, width, height, expires_in, twofa_enabled }
// image 是 data:image/png;base64,... 的内联位图：前端直接塞给 <img>，无需额外请求。
// 同时顺带告诉前端二要素是否开启（false 时登录页隐藏动态码输入框）。
async function opCaptcha(request, env) {
  const rl = rateLimit(`op-captcha:${clientIpOf(request)}`, 120, 60_000)
  if (!rl.ok) {
    return opJson(null, { error: 'rate limit exceeded' }, 429, { 'Retry-After': String(rl.retryAfter) })
  }
  let captcha = null
  try {
    captcha = await generateCaptcha(env)
  } catch (err) {
    console.error('[taildesk-cloud] captcha generate failed:', (err && err.message) || String(err))
    return opJson(null, { error: 'captcha not configured' }, 503)
  }
  const row = await env.DB.prepare('SELECT totp_secret FROM operator WHERE id = 1').first()
  return opJson(
    null,
    {
      token: captcha.token,
      image: `data:image/png;base64,${bytesToBase64(captcha.png)}`,
      mime: 'image/png',
      width: 160,
      height: 56,
      expires_in: Math.round(CAPTCHA_TTL_MS / 1000),
      twofa_enabled: !!String(row?.totp_secret || ''),
    },
    200,
    { 'Cache-Control': 'no-store' },
  )
}

async function opLogin(request, env, url) {
  const ip = clientIpOf(request)
  const rl = rateLimit(`op-login:${ip}`, 60, 60_000)
  if (!rl.ok) {
    const res = opJson(null, { error: 'rate limit exceeded' }, 429, { 'Retry-After': String(rl.retryAfter) })
    return res
  }
  const body = await readJsonBody(request)
  const now = Date.now()
  const row = await env.DB.prepare('SELECT * FROM operator WHERE id = 1').first()
  if (!row) return opJson(null, { error: 'operator not initialized' }, 503)

  const lockedUntil = Number(row.locked_until || 0)
  if (lockedUntil > now) {
    const retryAfter = Math.max(1, Math.ceil((lockedUntil - now) / 1000))
    await audit(env, request, {
      actor: 'anonymous',
      action: 'op.login.fail',
      targetType: 'operator',
      targetId: OP_USERNAME,
      detail: 'locked',
    })
    return opJson(null, { error: 'locked', retry_after: retryAfter }, 429, {
      'Retry-After': String(retryAfter),
    })
  }
  // 锁定期满后从 0 重新计数。
  let failed = lockedUntil !== 0 ? 0 : Number(row.failed_attempts || 0)

  // 第一道：图片验证码。先于密码校验，脚本无法靠“密码对不对”的响应差来探测。
  // 失败（错/过期/被篡改/缺失）一律计入失败次数，到阈值同样触发锁定。
  const captchaResult = await verifyCaptcha(env, body.captcha, body.captcha_token, now)
  if (!captchaResult.ok) {
    if (captchaResult.reason === 'misconfigured') {
      // 没配 CAPTCHA_SECRET 就拒绝登录：宁可后台进不去，也不能裸奔成只有密码。
      return opJson(null, { error: 'captcha not configured' }, 503)
    }
    failed += 1
    const shouldLock = failed >= LOCK_THRESHOLD
    const newLockedUntil = shouldLock ? now + LOCK_MS : 0
    await env.DB.prepare(
      'UPDATE operator SET failed_attempts = ?, locked_until = ?, updated_at = ? WHERE id = 1',
    )
      .bind(failed, newLockedUntil, now)
      .run()
    const expired = captchaResult.reason === 'expired'
    await audit(env, request, {
      actor: 'anonymous',
      action: CAPTCHA_AUDIT_FAIL,
      targetType: 'operator',
      targetId: OP_USERNAME,
      detail: expired ? 'captcha_expired' : `bad_captcha_${captchaResult.reason}`,
    })
    const payload = { error: expired ? 'captcha_expired' : 'captcha' }
    if (shouldLock) {
      await audit(env, request, {
        actor: 'anonymous',
        action: 'op.login.lock',
        targetType: 'operator',
        targetId: OP_USERNAME,
        detail: `验证码连续失败 ${failed} 次，锁定 15 分钟`,
      })
      payload.locked = true
      payload.retry_after = Math.ceil(LOCK_MS / 1000)
      return opJson(null, payload, 401, { 'Retry-After': String(Math.ceil(LOCK_MS / 1000)) })
    }
    return opJson(null, payload, 401)
  }

  const password = typeof body.password === 'string' ? body.password : ''
  let salt = null
  try {
    salt = base64ToBytes(String(row.password_salt || ''))
  } catch {
    salt = null
  }
  let computed = ''
  if (salt && password) {
    const iterations = Number(row.iterations) > 0 ? Number(row.iterations) : PBKDF2_ITERATIONS
    computed = await hashPassword(password, salt, iterations)
  }
  const passwordOk = !!salt && password.length > 0 && timingSafeEqual(computed, String(row.password_hash || ''))

  // 第二要素：totp_secret 为空 = 二要素已关闭，只校验密码；
  // 否则二选一——body.totp（6 位动态码）或 body.recovery（一次性恢复码）。
  let step = null
  let totpOk = false
  let secondKind = 'none'
  if (passwordOk) {
    const secret = String(row.totp_secret || '')
    if (!secret) {
      totpOk = true
      secondKind = 'none'
    } else if (typeof body.recovery === 'string' && body.recovery.trim()) {
      secondKind = 'recovery'
      totpOk = await consumeRecoveryCode(env, body.recovery, now)
    } else {
      secondKind = 'totp'
      const rawCode = body.totp
      const code = typeof rawCode === 'string' ? rawCode.replace(/[\s-]+/g, '') : ''
      if (!code) {
        // 密码正确但还没填动态码：不计失败次数，提示补全（设置页就是密码 + 动态码两个输入）。
        return opJson(
          null,
          { error: 'totp required', totp_required: true, recovery_allowed: true },
          401,
        )
      }
      step = await matchTotpStep(secret, code)
      totpOk = step !== null && step > Number(row.totp_last_step || 0)
    }
  }

  if (!passwordOk || !totpOk) {
    failed += 1
    const shouldLock = failed >= LOCK_THRESHOLD
    const newLockedUntil = shouldLock ? now + LOCK_MS : 0
    await env.DB.prepare(
      'UPDATE operator SET failed_attempts = ?, locked_until = ?, updated_at = ? WHERE id = 1',
    )
      .bind(failed, newLockedUntil, now)
      .run()
    const reason = !passwordOk
      ? 'bad_password'
      : secondKind === 'recovery'
        ? 'bad_recovery'
        : step === null
          ? 'bad_totp'
          : 'totp_replay'
    await audit(env, request, {
      actor: 'anonymous',
      action: 'op.login.fail',
      targetType: 'operator',
      targetId: OP_USERNAME,
      detail: reason,
    })
    const payload = { error: 'invalid credentials' }
    if (shouldLock) {
      await audit(env, request, {
        actor: 'anonymous',
        action: 'op.login.lock',
        targetType: 'operator',
        targetId: OP_USERNAME,
        detail: `密码/动态码连续失败 ${failed} 次，锁定 15 分钟`,
      })
      payload.locked = true
      payload.retry_after = Math.ceil(LOCK_MS / 1000)
      return opJson(null, payload, 401, { 'Retry-After': String(Math.ceil(LOCK_MS / 1000)) })
    }
    return opJson(null, payload, 401)
  }

  const token = newToken()
  const tokenHash = await sha256Hex(token)
  const expiresAt = now + SESSION_TTL_MS
  await env.DB.prepare(
    'INSERT INTO op_sessions (token_hash, username, expires_at, created_at, last_seen_at) VALUES (?, ?, ?, ?, ?)',
  )
    .bind(tokenHash, OP_USERNAME, expiresAt, now, now)
    .run()
  // 恢复码 / 免二要素登录时没有时间步，保留原来的 totp_last_step（该列 NOT NULL）。
  const nextLastStep = step === null ? Number(row.totp_last_step || 0) : step
  await env.DB.prepare(
    'UPDATE operator SET failed_attempts = 0, locked_until = 0, totp_last_step = ?, updated_at = ? WHERE id = 1',
  )
    .bind(nextLastStep, now)
    .run()
  // 顺便清理过期会话。
  await env.DB.prepare('DELETE FROM op_sessions WHERE expires_at <= ?').bind(now).run()
  await audit(env, request, {
    actor: OP_USERNAME,
    // 恢复码登录单独记一条，便于事后核对“用过备用码”。
    action: secondKind === 'recovery' ? 'login_recovery' : 'op.login.success',
    targetType: 'operator',
    targetId: OP_USERNAME,
    detail: secondKind === 'recovery' ? 'recovery code' : secondKind === 'none' ? '2fa disabled' : '',
  })
  return opJson(null, { ok: true, username: OP_USERNAME, expires_at: expiresAt }, 200, {
    'Set-Cookie': cookieHeader(token),
  })
}

async function opLogout(request, env) {
  let deleted = false
  const token = parseCookies(request)[COOKIE_NAME]
  if (token && token.length >= 20 && token.length <= 200) {
    const tokenHash = await sha256Hex(token)
    const result = await env.DB.prepare('DELETE FROM op_sessions WHERE token_hash = ?').bind(tokenHash).run()
    deleted = Number(result?.meta?.changes || 0) > 0
  }
  if (deleted) {
    await audit(env, request, {
      actor: OP_USERNAME,
      action: 'op.logout',
      targetType: 'operator',
      targetId: OP_USERNAME,
      detail: '',
    })
  }
  return opJson(null, { ok: true }, 200, { 'Set-Cookie': clearCookieHeader() })
}

async function opBootstrap(request, env) {
  const expected = env && env.OP_BOOTSTRAP
  if (!expected || typeof expected !== 'string') {
    return opJson(null, { error: 'bootstrap disabled' }, 503)
  }
  const rl = rateLimit(`op-bootstrap:${clientIpOf(request)}`, 10, 15 * 60_000)
  if (!rl.ok) {
    return opJson(null, { error: 'rate limit exceeded' }, 429, { 'Retry-After': String(rl.retryAfter) })
  }
  const body = await readJsonBody(request)
  const token = typeof body.token === 'string' ? body.token : ''
  const tokenOk =
    token.length > 0 && timingSafeEqual(await sha256Hex(token), await sha256Hex(expected))
  if (!tokenOk) {
    await audit(env, request, {
      actor: 'anonymous',
      action: 'op.bootstrap.fail',
      targetType: 'operator',
      targetId: OP_USERNAME,
      detail: 'invalid token',
    })
    return opJson(null, { error: 'invalid token' }, 403)
  }

  const existing = await env.DB.prepare('SELECT id FROM operator WHERE id = 1').first()
  if (existing) return opJson(null, { error: 'already initialized' }, 409)

  const password = typeof body.password === 'string' ? body.password : ''
  if (password.length < BOOTSTRAP_PASSWORD_MIN || password.length > PASSWORD_MAX) {
    return opJson(null, { error: 'invalid password' }, 400)
  }
  let secret = ''
  if (typeof body.totp_secret === 'string' && body.totp_secret.trim()) {
    secret = body.totp_secret.trim().toUpperCase().replace(/\s+/g, '').replace(/=+$/, '')
    const bytes = base32Decode(secret)
    if (!bytes || bytes.length < 10) return opJson(null, { error: 'invalid totp_secret' }, 400)
  } else {
    secret = generateTotpSecret()
  }

  const salt = crypto.getRandomValues(new Uint8Array(SALT_BYTES))
  const hash = await hashPassword(password, salt, PBKDF2_ITERATIONS)
  const now = Date.now()
  try {
    await env.DB.prepare(
      `INSERT INTO operator (id, username, password_hash, password_salt, iterations, totp_secret, totp_last_step, failed_attempts, locked_until, updated_at)
       VALUES (1, ?, ?, ?, ?, ?, 0, 0, 0, ?)`,
    )
      .bind(OP_USERNAME, hash, bytesToBase64(salt), PBKDF2_ITERATIONS, secret, now)
      .run()
  } catch (err) {
    if (/unique|constraint/i.test(String((err && err.message) || err))) {
      return opJson(null, { error: 'already initialized' }, 409)
    }
    throw err
  }
  await audit(env, request, {
    actor: 'system',
    action: 'op.bootstrap',
    targetType: 'operator',
    targetId: OP_USERNAME,
    detail: 'operator initialized',
  })
  return opJson(null, { ok: true, username: OP_USERNAME }, 200)
}

async function opMe(request, env, url, auth) {
  const row = await env.DB.prepare('SELECT totp_secret FROM operator WHERE id = 1').first()
  // 只回白名单：二要素是否启用（totp_secret 本身绝不下发）。
  return opJson(auth, {
    username: auth.username,
    twofa_enabled: !!String(row?.totp_secret || ''),
  })
}

async function opPassword(request, env, url, auth) {
  const body = await readJsonBody(request)
  const oldPassword = typeof body.old_password === 'string' ? body.old_password : ''
  const newPassword = typeof body.new_password === 'string' ? body.new_password : ''
  if (newPassword.length < PASSWORD_MIN || newPassword.length > PASSWORD_MAX) {
    return opJson(auth, { error: 'invalid new password' }, 400)
  }
  if (newPassword === oldPassword) {
    return opJson(auth, { error: 'new password must differ from old password' }, 400)
  }
  const row = await env.DB.prepare('SELECT * FROM operator WHERE id = 1').first()
  if (!row) return opJson(auth, { error: 'operator not initialized' }, 503)
  let salt = null
  try {
    salt = base64ToBytes(String(row.password_salt || ''))
  } catch {
    salt = null
  }
  let computed = ''
  if (salt && oldPassword) {
    const iterations = Number(row.iterations) > 0 ? Number(row.iterations) : PBKDF2_ITERATIONS
    computed = await hashPassword(oldPassword, salt, iterations)
  }
  if (!salt || !oldPassword || !timingSafeEqual(computed, String(row.password_hash || ''))) {
    await audit(env, request, {
      actor: auth.username,
      action: 'op.password.fail',
      targetType: 'operator',
      targetId: OP_USERNAME,
      detail: 'bad old password',
    })
    return opJson(auth, { error: 'invalid old password' }, 401)
  }
  const newSalt = crypto.getRandomValues(new Uint8Array(SALT_BYTES))
  const newHash = await hashPassword(newPassword, newSalt, PBKDF2_ITERATIONS)
  const now = Date.now()
  await env.DB.prepare(
    'UPDATE operator SET password_hash = ?, password_salt = ?, iterations = ?, updated_at = ? WHERE id = 1',
  )
    .bind(newHash, bytesToBase64(newSalt), PBKDF2_ITERATIONS, now)
    .run()
  // 改密后失效其它会话，保留当前会话。
  await env.DB.prepare('DELETE FROM op_sessions WHERE username = ? AND token_hash != ?')
    .bind(OP_USERNAME, auth.tokenHash)
    .run()
  await audit(env, request, {
    actor: auth.username,
    action: 'op.password.change',
    targetType: 'operator',
    targetId: OP_USERNAME,
    detail: 'other sessions revoked',
  })
  return opJson(auth, { ok: true })
}

// ---------------------------------------------------------------------------
// 恢复码 / 二要素开关（全部需要 Cookie 会话）
// ---------------------------------------------------------------------------

// 复核密码（改二要素这类敏感操作要求重新输入密码）。
async function checkOperatorPassword(row, password) {
  if (!row || typeof password !== 'string' || !password) return false
  let salt = null
  try {
    salt = base64ToBytes(String(row.password_salt || ''))
  } catch {
    salt = null
  }
  if (!salt) return false
  const iterations = Number(row.iterations) > 0 ? Number(row.iterations) : PBKDF2_ITERATIONS
  const computed = await hashPassword(password, salt, iterations)
  return timingSafeEqual(computed, String(row.password_hash || ''))
}

// GET /api/lg051222/recovery → {total, available, created_at}（不含明文、不含哈希）
async function opRecoveryStatus(request, env, url, auth) {
  const result = await env.DB.prepare(
    'SELECT used_at, created_at FROM operator_recovery ORDER BY created_at DESC',
  ).all()
  const rows = (result && result.results) || []
  let available = 0
  for (const row of rows) {
    if (row.used_at === null || row.used_at === undefined) available += 1
  }
  return opJson(auth, {
    total: rows.length,
    available,
    created_at: rows.length ? Number(rows[0].created_at || 0) : 0,
  })
}

// POST /api/lg051222/recovery/regenerate → {ok, count, codes, created_at}
// codes 是唯一一次出现的明文；旧恢复码在这一步全部作废。
async function opRecoveryRegenerate(request, env, url, auth) {
  const now = Date.now()
  const codes = await regenerateRecoveryCodes(env, now)
  await audit(env, request, {
    actor: auth.username,
    action: 'op.recovery.regenerate',
    targetType: 'operator',
    targetId: OP_USERNAME,
    detail: `${codes.length} 个恢复码已重新生成，旧码作废`,
  })
  return opJson(auth, { ok: true, count: codes.length, codes, created_at: now })
}

// POST /api/lg051222/2fa/setup → {secret, uri}
// 只生成并返回，不落库；确认 6 位码后再调 /2fa/enable 才真正启用。
async function opTwoFactorSetup(request, env, url, auth) {
  const row = await env.DB.prepare('SELECT totp_secret FROM operator WHERE id = 1').first()
  if (!row) return opJson(auth, { error: 'operator not initialized' }, 503)
  if (String(row.totp_secret || '')) return opJson(auth, { error: '2fa already enabled' }, 409)
  const secret = generateTotpSecret()
  await audit(env, request, {
    actor: auth.username,
    action: 'op.2fa.setup',
    targetType: 'operator',
    targetId: OP_USERNAME,
    detail: '生成待确认的 TOTP 密钥',
  })
  return opJson(auth, { secret, uri: buildOtpauthUri(OP_USERNAME, secret) })
}

// POST /api/lg051222/2fa/enable {secret, code} → {ok, twofa_enabled:true}
// 用刚生成的 secret 校验一次动态码，通过才写入 operator.totp_secret。
async function opTwoFactorEnable(request, env, url, auth) {
  const body = await readJsonBody(request)
  const rawSecret =
    typeof body.secret === 'string'
      ? body.secret.trim().toUpperCase().replace(/\s+/g, '').replace(/=+$/, '')
      : ''
  const bytes = rawSecret ? base32Decode(rawSecret) : null
  if (!bytes || bytes.length < 10) return opJson(auth, { error: 'invalid secret' }, 400)
  const row = await env.DB.prepare('SELECT totp_secret FROM operator WHERE id = 1').first()
  if (!row) return opJson(auth, { error: 'operator not initialized' }, 503)
  if (String(row.totp_secret || '')) return opJson(auth, { error: '2fa already enabled' }, 409)
  const code = typeof body.code === 'string' ? body.code.replace(/[\s-]+/g, '') : ''
  const step = await matchTotpStep(rawSecret, code)
  if (step === null) return opJson(auth, { error: 'invalid code' }, 400)
  const now = Date.now()
  await env.DB.prepare(
    'UPDATE operator SET totp_secret = ?, totp_last_step = ?, updated_at = ? WHERE id = 1',
  )
    .bind(rawSecret, step, now)
    .run()
  await audit(env, request, {
    actor: auth.username,
    action: 'op.2fa.enable',
    targetType: 'operator',
    targetId: OP_USERNAME,
    detail: '二要素已启用',
  })
  return opJson(auth, { ok: true, twofa_enabled: true })
}

// POST /api/lg051222/2fa/disable {password, code?|recovery?} → {ok, twofa_enabled:false}
// 兜底开关：清空 operator.totp_secret 后，登录只校验密码。
async function opTwoFactorDisable(request, env, url, auth) {
  const body = await readJsonBody(request)
  const row = await env.DB.prepare('SELECT * FROM operator WHERE id = 1').first()
  if (!row) return opJson(auth, { error: 'operator not initialized' }, 503)
  const secret = String(row.totp_secret || '')
  if (!secret) return opJson(auth, { error: '2fa already disabled' }, 409)

  const password = typeof body.password === 'string' ? body.password : ''
  if (!password) return opJson(auth, { error: 'password required' }, 400)
  if (!(await checkOperatorPassword(row, password))) {
    await audit(env, request, {
      actor: auth.username,
      action: 'op.2fa.disable.fail',
      targetType: 'operator',
      targetId: OP_USERNAME,
      detail: 'bad password',
    })
    return opJson(auth, { error: 'invalid password' }, 401)
  }

  const now = Date.now()
  let secondOk = false
  if (typeof body.recovery === 'string' && body.recovery.trim()) {
    secondOk = await consumeRecoveryCode(env, body.recovery, now)
  } else {
    const code = typeof body.code === 'string' ? body.code.replace(/[\s-]+/g, '') : ''
    const step = await matchTotpStep(secret, code)
    secondOk = step !== null && step > Number(row.totp_last_step || 0)
  }
  if (!secondOk) {
    await audit(env, request, {
      actor: auth.username,
      action: 'op.2fa.disable.fail',
      targetType: 'operator',
      targetId: OP_USERNAME,
      detail: 'bad second factor',
    })
    return opJson(auth, { error: 'invalid second factor' }, 401)
  }

  await env.DB.prepare(
    "UPDATE operator SET totp_secret = '', totp_last_step = 0, updated_at = ? WHERE id = 1",
  )
    .bind(now)
    .run()
  await audit(env, request, {
    actor: auth.username,
    action: 'op.2fa.disable',
    targetType: 'operator',
    targetId: OP_USERNAME,
    detail: '二要素已关闭，登录仅需密码',
  })
  return opJson(auth, { ok: true, twofa_enabled: false })
}

// ---------------------------------------------------------------------------
// 概览统计
// ---------------------------------------------------------------------------

// 以北京时间（UTC+8）为“今日”的起点，返回毫秒时间戳。
function startOfTodayShanghai(now) {
  const offset = 8 * 60 * 60 * 1000
  const day = 24 * 60 * 60 * 1000
  return Math.floor((now + offset) / day) * day - offset
}

async function opStats(request, env, url, auth) {
  const db = env.DB
  const now = Date.now()
  const todayStart = startOfTodayShanghai(now)
  const onlineCutoff = now - ONLINE_WINDOW_MS
  const flagJoin = 'LEFT JOIN op_user_flags f ON f.username = a.username'
  const activeWhere = 'f.deleted_at IS NULL'

  const [usersTotal, usersDisabled, usersDeleted, devicesTotal, devicesOnline, todayNew] =
    await Promise.all([
      db.prepare(`SELECT COUNT(*) AS c FROM td_accounts a ${flagJoin} WHERE ${activeWhere}`).first(),
      db
        .prepare(`SELECT COUNT(*) AS c FROM td_accounts a ${flagJoin} WHERE ${activeWhere} AND f.disabled = 1`)
        .first(),
      db
        .prepare(`SELECT COUNT(*) AS c FROM td_accounts a ${flagJoin} WHERE f.deleted_at IS NOT NULL`)
        .first(),
      db
        .prepare(
          `SELECT COUNT(*) AS c FROM td_devices d JOIN td_accounts a ON a.username = d.username ${flagJoin} WHERE ${activeWhere}`,
        )
        .first(),
      db
        .prepare(
          `SELECT COUNT(*) AS c FROM td_devices d JOIN td_accounts a ON a.username = d.username ${flagJoin} WHERE ${activeWhere} AND d.last_seen > 0 AND d.last_seen > ?`,
        )
        .bind(onlineCutoff)
        .first(),
      db
        .prepare(
          `SELECT COUNT(*) AS c FROM td_accounts a ${flagJoin} WHERE ${activeWhere} AND a.created_at >= ?`,
        )
        .bind(todayStart)
        .first(),
    ])

  const recent = await db
    .prepare(
      `SELECT a.username, a.last_login FROM td_accounts a ${flagJoin} WHERE ${activeWhere} AND a.last_login > 0 ORDER BY a.last_login DESC LIMIT 8`,
    )
    .all()
  const platformRows = await db
    .prepare(
      `SELECT COALESCE(NULLIF(d.platform, ''), 'unknown') AS platform, COUNT(*) AS count
       FROM td_devices d JOIN td_accounts a ON a.username = d.username ${flagJoin}
       WHERE ${activeWhere}
       GROUP BY COALESCE(NULLIF(d.platform, ''), 'unknown') ORDER BY count DESC, platform ASC`,
    )
    .all()

  let releases = null
  try {
    releases = await listLatestReleases(env, url.origin)
  } catch (err) {
    console.error('[taildesk-cloud] stats releases failed:', (err && err.message) || String(err))
  }

  return opJson(auth, {
    users_total: Number(usersTotal?.c || 0),
    users_disabled: Number(usersDisabled?.c || 0),
    users_deleted: Number(usersDeleted?.c || 0),
    devices_total: Number(devicesTotal?.c || 0),
    devices_online: Number(devicesOnline?.c || 0),
    online_window_ms: ONLINE_WINDOW_MS,
    today_registrations: Number(todayNew?.c || 0),
    recent_logins: (recent?.results || []).map((r) => ({
      username: r.username,
      last_login: Number(r.last_login || 0),
    })),
    device_platforms: (platformRows?.results || []).map((r) => ({
      platform: r.platform || 'unknown',
      count: Number(r.count || 0),
    })),
    releases,
  })
}

// ---------------------------------------------------------------------------
// 用户管理
// ---------------------------------------------------------------------------

async function loadAccount(db, username) {
  return db
    .prepare(
      `SELECT a.username, a.created_at, a.last_login, a.totp_enabled,
              COALESCE(f.disabled, 0) AS disabled, f.deleted_at
       FROM td_accounts a LEFT JOIN op_user_flags f ON f.username = a.username
       WHERE a.username = ?`,
    )
    .bind(username)
    .first()
}

function mapUser(row) {
  const deletedAt = row.deleted_at === null || row.deleted_at === undefined ? null : Number(row.deleted_at)
  return {
    id: row.username,
    username: row.username,
    created_at: Number(row.created_at || 0),
    last_login: Number(row.last_login || 0),
    disabled: Number(row.disabled) === 1,
    deleted: deletedAt !== null,
    deleted_at: deletedAt,
    totp_enabled: Number(row.totp_enabled) === 1,
  }
}

async function opUsers(request, env, url, auth) {
  const db = env.DB
  const q = String(url.searchParams.get('q') || '').trim().slice(0, 64)
  const page = intParam(url.searchParams.get('page'), 1, 1, 1_000_000)
  const pageSize = intParam(url.searchParams.get('page_size'), 20, 1, 100)
  const where = ['f.deleted_at IS NULL']
  const params = []
  if (q) {
    where.push("a.username LIKE ? ESCAPE '\\'")
    params.push(`%${escapeLike(q)}%`)
  }
  const whereSql = `WHERE ${where.join(' AND ')}`
  const totalRow = await db
    .prepare(`SELECT COUNT(*) AS c FROM td_accounts a LEFT JOIN op_user_flags f ON f.username = a.username ${whereSql}`)
    .bind(...params)
    .first()
  const rows = await db
    .prepare(
      `SELECT a.username, a.created_at, a.last_login, a.totp_enabled,
              COALESCE(f.disabled, 0) AS disabled, f.deleted_at,
              (SELECT COUNT(*) FROM td_devices d WHERE d.username = a.username) AS device_count
       FROM td_accounts a LEFT JOIN op_user_flags f ON f.username = a.username
       ${whereSql}
       ORDER BY a.created_at DESC, a.username ASC
       LIMIT ? OFFSET ?`,
    )
    .bind(...params, pageSize, (page - 1) * pageSize)
    .all()
  const items = (rows?.results || []).map((r) => ({
    ...mapUser(r),
    device_count: Number(r.device_count || 0),
  }))
  return opJson(auth, { items, total: Number(totalRow?.c || 0), page, page_size: pageSize })
}

async function opUserDetail(request, env, url, auth, username) {
  const db = env.DB
  const row = await loadAccount(db, username)
  if (!row) return opJson(auth, { error: 'user not found' }, 404)
  const devices = await db
    .prepare('SELECT device_id, name, platform, last_seen FROM td_devices WHERE username = ? ORDER BY last_seen DESC, device_id ASC')
    .bind(username)
    .all()
  const now = Date.now()
  const deviceItems = (devices?.results || []).map((d) => ({
    device_id: d.device_id,
    name: d.name || '',
    platform: d.platform || '',
    last_seen: Number(d.last_seen || 0),
    online: Number(d.last_seen || 0) > 0 && now - Number(d.last_seen || 0) < ONLINE_WINDOW_MS,
  }))
  const abCount = await db
    .prepare('SELECT COUNT(*) AS c FROM td_addressbook WHERE username = ?')
    .bind(username)
    .first()
  return opJson(auth, {
    user: { ...mapUser(row), device_count: deviceItems.length, addressbook_count: Number(abCount?.c || 0) },
    devices: deviceItems,
  })
}

function requireConfirm(body) {
  return body && body.confirm === true
}

async function opUserDisable(request, env, url, auth, username) {
  const body = await readJsonBody(request)
  if (!requireConfirm(body)) return opJson(auth, { error: 'confirm required' }, 400)
  const db = env.DB
  const user = await loadAccount(db, username)
  if (!user) return opJson(auth, { error: 'user not found' }, 404)
  if (user.deleted_at !== null && user.deleted_at !== undefined) {
    return opJson(auth, { error: 'user deleted' }, 409)
  }
  const now = Date.now()
  await db
    .prepare(
      `INSERT INTO op_user_flags (username, disabled, deleted_at, updated_at) VALUES (?, 1, NULL, ?)
       ON CONFLICT(username) DO UPDATE SET disabled = 1, updated_at = excluded.updated_at`,
    )
    .bind(username, now)
    .run()
  await db.prepare('DELETE FROM td_sessions WHERE username = ?').bind(username).run()
  await audit(env, request, {
    actor: auth.username,
    action: 'user.disable',
    targetType: 'user',
    targetId: username,
    detail: 'sessions revoked',
  })
  return opJson(auth, { ok: true, username, disabled: true })
}

async function opUserEnable(request, env, url, auth, username) {
  const db = env.DB
  const user = await loadAccount(db, username)
  if (!user) return opJson(auth, { error: 'user not found' }, 404)
  if (user.deleted_at !== null && user.deleted_at !== undefined) {
    return opJson(auth, { error: 'user deleted' }, 409)
  }
  const now = Date.now()
  await db
    .prepare(
      `INSERT INTO op_user_flags (username, disabled, deleted_at, updated_at) VALUES (?, 0, NULL, ?)
       ON CONFLICT(username) DO UPDATE SET disabled = 0, updated_at = excluded.updated_at`,
    )
    .bind(username, now)
    .run()
  await audit(env, request, {
    actor: auth.username,
    action: 'user.enable',
    targetType: 'user',
    targetId: username,
    detail: '',
  })
  return opJson(auth, { ok: true, username, disabled: false })
}

function randomTempPassword(length = 16) {
  const alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789'
  const out = []
  const buf = new Uint8Array(1)
  const limit = 256 - (256 % alphabet.length)
  while (out.length < length) {
    crypto.getRandomValues(buf)
    if (buf[0] >= limit) continue
    out.push(alphabet[buf[0] % alphabet.length])
  }
  return out.join('')
}

async function opUserResetPassword(request, env, url, auth, username) {
  const body = await readJsonBody(request)
  if (!requireConfirm(body)) return opJson(auth, { error: 'confirm required' }, 400)
  const db = env.DB
  const user = await loadAccount(db, username)
  if (!user) return opJson(auth, { error: 'user not found' }, 404)
  if (user.deleted_at !== null && user.deleted_at !== undefined) {
    return opJson(auth, { error: 'user deleted' }, 409)
  }
  const tempPassword = randomTempPassword(16)
  const salt = crypto.getRandomValues(new Uint8Array(SALT_BYTES))
  const hash = await hashPassword(tempPassword, salt, PBKDF2_ITERATIONS)
  await db
    .prepare("UPDATE td_accounts SET salt = ?, hash = ?, algo = 'pbkdf2-sha256' WHERE username = ?")
    .bind(bytesToBase64(salt), hash, username)
    .run()
  await db.prepare('DELETE FROM td_sessions WHERE username = ?').bind(username).run()
  await audit(env, request, {
    actor: auth.username,
    action: 'user.reset_password',
    targetType: 'user',
    targetId: username,
    detail: 'sessions revoked',
  })
  // 一次性明文临时密码：只在这一次响应里返回，不写审计、不落库明文。
  return opJson(auth, { ok: true, username, temp_password: tempPassword })
}

async function opUserResetTotp(request, env, url, auth, username) {
  const body = await readJsonBody(request)
  if (!requireConfirm(body)) return opJson(auth, { error: 'confirm required' }, 400)
  const db = env.DB
  const user = await loadAccount(db, username)
  if (!user) return opJson(auth, { error: 'user not found' }, 404)
  if (user.deleted_at !== null && user.deleted_at !== undefined) {
    return opJson(auth, { error: 'user deleted' }, 409)
  }
  await db
    .prepare("UPDATE td_accounts SET totp_secret = '', totp_enabled = 0, totp_last_step = 0 WHERE username = ?")
    .bind(username)
    .run()
  await db.prepare('DELETE FROM td_sessions WHERE username = ?').bind(username).run()
  await audit(env, request, {
    actor: auth.username,
    action: 'user.reset_totp',
    targetType: 'user',
    targetId: username,
    detail: 'totp binding cleared; sessions revoked',
  })
  return opJson(auth, { ok: true, username, totp_enabled: false })
}

async function opUserDelete(request, env, url, auth, username) {
  const body = await readJsonBody(request)
  if (!requireConfirm(body)) return opJson(auth, { error: 'confirm required' }, 400)
  const db = env.DB
  const user = await loadAccount(db, username)
  if (!user) return opJson(auth, { error: 'user not found' }, 404)
  if (user.deleted_at !== null && user.deleted_at !== undefined) {
    return opJson(auth, { error: 'user deleted' }, 409)
  }
  const now = Date.now()
  await db
    .prepare(
      `INSERT INTO op_user_flags (username, disabled, deleted_at, updated_at) VALUES (?, 1, ?, ?)
       ON CONFLICT(username) DO UPDATE SET disabled = 1, deleted_at = excluded.deleted_at, updated_at = excluded.updated_at`,
    )
    .bind(username, now, now)
    .run()
  await db
    .prepare("UPDATE td_accounts SET totp_secret = '', totp_enabled = 0, totp_last_step = 0 WHERE username = ?")
    .bind(username)
    .run()
  await db.prepare('DELETE FROM td_sessions WHERE username = ?').bind(username).run()
  await audit(env, request, {
    actor: auth.username,
    action: 'user.delete',
    targetType: 'user',
    targetId: username,
    detail: 'soft delete; devices and addressbook retained',
  })
  return opJson(auth, { ok: true, username, deleted: true, soft: true })
}

// ---------------------------------------------------------------------------
// 设备管理
// ---------------------------------------------------------------------------

function encodeDeviceRef(username, deviceId) {
  return bytesToBase64Url(encoder.encode(JSON.stringify([username, deviceId])))
}

function decodeDeviceRef(raw) {
  try {
    if (typeof raw !== 'string' || !/^[A-Za-z0-9_-]{1,2000}$/.test(raw)) return null
    let b64 = raw.replace(/-/g, '+').replace(/_/g, '/')
    while (b64.length % 4) b64 += '='
    const arr = JSON.parse(decoder.decode(base64ToBytes(b64)))
    if (!Array.isArray(arr) || arr.length !== 2) return null
    if (typeof arr[0] !== 'string' || typeof arr[1] !== 'string' || !arr[0] || !arr[1]) return null
    if (arr[0].length > 64 || arr[1].length > 256) return null
    return { username: arr[0], deviceId: arr[1] }
  } catch {
    return null
  }
}

async function opDevices(request, env, url, auth) {
  const db = env.DB
  const q = String(url.searchParams.get('q') || '').trim().slice(0, 64)
  const page = intParam(url.searchParams.get('page'), 1, 1, 1_000_000)
  const pageSize = intParam(url.searchParams.get('page_size'), 20, 1, 100)
  const where = ['f.deleted_at IS NULL']
  const params = []
  if (q) {
    where.push(
      "(d.username LIKE ? ESCAPE '\\' OR d.device_id LIKE ? ESCAPE '\\' OR d.name LIKE ? ESCAPE '\\' OR d.platform LIKE ? ESCAPE '\\')",
    )
    const like = `%${escapeLike(q)}%`
    params.push(like, like, like, like)
  }
  const whereSql = `WHERE ${where.join(' AND ')}`
  const totalRow = await db
    .prepare(
      `SELECT COUNT(*) AS c FROM td_devices d JOIN td_accounts a ON a.username = d.username
       LEFT JOIN op_user_flags f ON f.username = d.username ${whereSql}`,
    )
    .bind(...params)
    .first()
  const rows = await db
    .prepare(
      `SELECT d.username, d.device_id, d.name, d.platform, d.last_seen
       FROM td_devices d JOIN td_accounts a ON a.username = d.username
       LEFT JOIN op_user_flags f ON f.username = d.username
       ${whereSql}
       ORDER BY d.last_seen DESC, d.username ASC, d.device_id ASC
       LIMIT ? OFFSET ?`,
    )
    .bind(...params, pageSize, (page - 1) * pageSize)
    .all()
  const now = Date.now()
  const items = (rows?.results || []).map((d) => {
    const lastSeen = Number(d.last_seen || 0)
    return {
      id: encodeDeviceRef(d.username, d.device_id),
      username: d.username,
      device_id: d.device_id,
      name: d.name || '',
      platform: d.platform || '',
      last_seen: lastSeen,
      online: lastSeen > 0 && now - lastSeen < ONLINE_WINDOW_MS,
    }
  })
  return opJson(auth, { items, total: Number(totalRow?.c || 0), page, page_size: pageSize })
}

async function opDeviceDelete(request, env, url, auth, rawId) {
  const body = await readJsonBody(request)
  if (!requireConfirm(body)) return opJson(auth, { error: 'confirm required' }, 400)
  const ref = decodeDeviceRef(safeDecode(rawId))
  if (!ref) return opJson(auth, { error: 'invalid device id' }, 400)
  const db = env.DB
  const existing = await db
    .prepare('SELECT username, device_id, name, platform FROM td_devices WHERE username = ? AND device_id = ?')
    .bind(ref.username, ref.deviceId)
    .first()
  if (!existing) return opJson(auth, { error: 'device not found' }, 404)
  const result = await db
    .prepare('DELETE FROM td_devices WHERE username = ? AND device_id = ?')
    .bind(ref.username, ref.deviceId)
    .run()
  if (Number(result?.meta?.changes || 0) === 0) return opJson(auth, { error: 'device not found' }, 404)
  await audit(env, request, {
    actor: auth.username,
    action: 'device.delete',
    targetType: 'device',
    targetId: `${ref.username}/${ref.deviceId}`.slice(0, 256),
    detail: JSON.stringify({ username: ref.username, name: existing.name || '', platform: existing.platform || '' }),
  })
  return opJson(auth, { ok: true, id: rawId, username: ref.username, device_id: ref.deviceId })
}

// ---------------------------------------------------------------------------
// 审计日志
// ---------------------------------------------------------------------------

async function opAudit(request, env, url, auth) {
  const db = env.DB
  const page = intParam(url.searchParams.get('page'), 1, 1, 1_000_000)
  const pageSize = intParam(url.searchParams.get('page_size'), 30, 1, 100)
  const action = String(url.searchParams.get('action') || '').trim().slice(0, 64)
  const actor = String(url.searchParams.get('actor') || '').trim().slice(0, 64)
  const where = []
  const params = []
  if (action) {
    where.push("action LIKE ? ESCAPE '\\'")
    params.push(`${escapeLike(action)}%`)
  }
  if (actor) {
    where.push('actor = ?')
    params.push(actor)
  }
  const whereSql = where.length ? `WHERE ${where.join(' AND ')}` : ''
  const totalRow = await db
    .prepare(`SELECT COUNT(*) AS c FROM op_audit_log ${whereSql}`)
    .bind(...params)
    .first()
  const rows = await db
    .prepare(
      `SELECT id, actor, action, target_type, target_id, detail, ip, ua, created_at
       FROM op_audit_log ${whereSql} ORDER BY id DESC LIMIT ? OFFSET ?`,
    )
    .bind(...params, pageSize, (page - 1) * pageSize)
    .all()
  const items = (rows?.results || []).map((r) => ({
    id: Number(r.id),
    actor: r.actor || '',
    action: r.action || '',
    target_type: r.target_type || '',
    target_id: r.target_id || '',
    detail: r.detail || '',
    ip: r.ip || '',
    ua: r.ua || '',
    created_at: Number(r.created_at || 0),
  }))
  return opJson(auth, { items, total: Number(totalRow?.c || 0), page, page_size: pageSize })
}

// ---------------------------------------------------------------------------
// 版本发布（只读）
// ---------------------------------------------------------------------------

async function opReleases(request, env, url, auth) {
  if (!env.DOWNLOADS) return opJson(auth, { error: 'downloads not configured' }, 503)
  const platforms = await listLatestReleases(env, url.origin)
  const ordered = {}
  for (const p of PLATFORMS) ordered[p] = platforms ? platforms[p] : null
  return opJson(auth, { platforms: ordered, generated_at: Date.now() })
}

// ---------------------------------------------------------------------------
// 短 ID 管理
// ---------------------------------------------------------------------------

function mapShortId(row) {
  return {
    short_id: row.short_id,
    address: row.address,
    name: row.name || '',
    platform: row.platform || '',
    owner: row.owner || '',
    created_at: Number(row.created_at || 0),
    updated_at: Number(row.updated_at || 0),
    last_seen: Number(row.last_seen || 0),
  }
}

async function opShortIds(request, env, url, auth) {
  const db = env.DB
  const q = String(url.searchParams.get('q') || '').trim().slice(0, 64)
  const page = intParam(url.searchParams.get('page'), 1, 1, 1_000_000)
  const pageSize = intParam(url.searchParams.get('page_size'), 20, 1, 100)
  const where = []
  const params = []
  if (q) {
    const like = `%${escapeLike(q)}%`
    where.push(
      "(short_id LIKE ? ESCAPE '\\' OR address LIKE ? ESCAPE '\\' OR name LIKE ? ESCAPE '\\' OR owner LIKE ? ESCAPE '\\' OR platform LIKE ? ESCAPE '\\')",
    )
    params.push(like, like, like, like, like)
  }
  const whereSql = where.length ? `WHERE ${where.join(' AND ')}` : ''
  const totalRow = await db
    .prepare(`SELECT COUNT(*) AS c FROM short_ids ${whereSql}`)
    .bind(...params)
    .first()
  const rows = await db
    .prepare(
      `SELECT short_id, address, name, platform, owner, created_at, updated_at, last_seen
       FROM short_ids ${whereSql} ORDER BY created_at DESC, short_id ASC LIMIT ? OFFSET ?`,
    )
    .bind(...params, pageSize, (page - 1) * pageSize)
    .all()
  return opJson(auth, {
    items: (rows?.results || []).map(mapShortId),
    total: Number(totalRow?.c || 0),
    page,
    page_size: pageSize,
  })
}

async function opShortIdResolveByAddress(request, env, url, auth) {
  const address = normalizeAddress(url.searchParams.get('address'))
  if (!address) return opJson(auth, { error: 'invalid address' }, 400)
  const row = await env.DB.prepare(
    'SELECT short_id, address, name, platform, owner, created_at, updated_at, last_seen FROM short_ids WHERE address = ?',
  )
    .bind(address)
    .first()
  if (!row) return opJson(auth, { error: 'not found' }, 404)
  return opJson(auth, { item: mapShortId(row) })
}

async function opShortIdDelete(request, env, url, auth, rawId) {
  const body = await readJsonBody(request)
  if (!requireConfirm(body)) return opJson(auth, { error: 'confirm required' }, 400)
  const shortId = normalizeShortId(safeDecode(rawId))
  if (!shortId) return opJson(auth, { error: 'bad id' }, 400)
  const db = env.DB
  const existing = await db
    .prepare('SELECT short_id, address, name, platform, owner FROM short_ids WHERE short_id = ?')
    .bind(shortId)
    .first()
  if (!existing) return opJson(auth, { error: 'not found' }, 404)
  await db.prepare('DELETE FROM short_ids WHERE short_id = ?').bind(shortId).run()
  await audit(env, request, {
    actor: auth.username,
    action: 'shortid.unbind',
    targetType: 'short_id',
    targetId: shortId,
    detail: JSON.stringify({
      address: existing.address,
      owner: existing.owner || '',
      name: existing.name || '',
      platform: existing.platform || '',
    }),
  })
  return opJson(auth, { ok: true, short_id: shortId })
}

// ---------------------------------------------------------------------------
// 路由
// ---------------------------------------------------------------------------

const RULES = [
  // 无需 Cookie 会话的入口（bootstrap 需要一次性 token；login 自带验证码 + 密码 + 可选 TOTP）。
  { re: /^\/api\/lg051222\/captcha$/, methods: { GET: opCaptcha }, auth: false },
  { re: /^\/api\/lg051222\/login$/, methods: { POST: opLogin }, auth: false },
  { re: /^\/api\/lg051222\/bootstrap$/, methods: { POST: opBootstrap }, auth: false },
  { re: /^\/api\/lg051222\/logout$/, methods: { POST: opLogout }, auth: false },

  { re: /^\/api\/lg051222\/me$/, methods: { GET: opMe } },
  { re: /^\/api\/lg051222\/password$/, methods: { POST: opPassword } },

  // 恢复码（一次性备用二要素）与二要素开关。
  { re: /^\/api\/lg051222\/recovery$/, methods: { GET: opRecoveryStatus } },
  { re: /^\/api\/lg051222\/recovery\/regenerate$/, methods: { POST: opRecoveryRegenerate } },
  { re: /^\/api\/lg051222\/2fa\/setup$/, methods: { POST: opTwoFactorSetup } },
  { re: /^\/api\/lg051222\/2fa\/enable$/, methods: { POST: opTwoFactorEnable } },
  { re: /^\/api\/lg051222\/2fa\/disable$/, methods: { POST: opTwoFactorDisable } },

  { re: /^\/api\/lg051222\/stats$/, methods: { GET: opStats } },

  { re: /^\/api\/lg051222\/users$/, methods: { GET: opUsers } },
  {
    re: /^\/api\/lg051222\/users\/([^/]+)\/disable$/,
    methods: { POST: (req, env, url, auth, m) => bindUser(opUserDisable, req, env, url, auth, m[1]) },
  },
  {
    re: /^\/api\/lg051222\/users\/([^/]+)\/enable$/,
    methods: { POST: (req, env, url, auth, m) => bindUser(opUserEnable, req, env, url, auth, m[1]) },
  },
  {
    re: /^\/api\/lg051222\/users\/([^/]+)\/reset-password$/,
    methods: { POST: (req, env, url, auth, m) => bindUser(opUserResetPassword, req, env, url, auth, m[1]) },
  },
  {
    re: /^\/api\/lg051222\/users\/([^/]+)\/reset-totp$/,
    methods: { POST: (req, env, url, auth, m) => bindUser(opUserResetTotp, req, env, url, auth, m[1]) },
  },
  {
    re: /^\/api\/lg051222\/users\/([^/]+)$/,
    methods: {
      GET: (req, env, url, auth, m) => bindUser(opUserDetail, req, env, url, auth, m[1]),
      DELETE: (req, env, url, auth, m) => bindUser(opUserDelete, req, env, url, auth, m[1]),
    },
  },

  { re: /^\/api\/lg051222\/devices$/, methods: { GET: opDevices } },
  {
    re: /^\/api\/lg051222\/devices\/([^/]+)$/,
    methods: { DELETE: (req, env, url, auth, m) => opDeviceDelete(req, env, url, auth, m[1]) },
  },

  { re: /^\/api\/lg051222\/audit$/, methods: { GET: opAudit } },
  { re: /^\/api\/lg051222\/releases$/, methods: { GET: opReleases } },

  { re: /^\/api\/lg051222\/shortids$/, methods: { GET: opShortIds } },
  { re: /^\/api\/lg051222\/shortids\/resolve$/, methods: { GET: opShortIdResolveByAddress } },
  {
    re: /^\/api\/lg051222\/shortids\/([^/]+)$/,
    methods: { DELETE: (req, env, url, auth, m) => opShortIdDelete(req, env, url, auth, m[1]) },
  },
]

async function bindUser(handler, request, env, url, auth, rawUsername) {
  const username = safeDecode(rawUsername)
  if (!username || username.length < 1 || username.length > 64) {
    return opJson(auth, { error: 'user not found' }, 404)
  }
  return handler(request, env, url, auth, username)
}

// 入口：/api/lg051222/* 统一走这里；返回 Response。
export async function handleOperator(request, env, url) {
  const path = pathOf(url)
  const method = request.method.toUpperCase()
  const ip = clientIpOf(request)

  // 基本 IP 限流：所有管理接口合计 900 次/分钟。
  const general = rateLimit(`op:api:${ip}`, 900, 60_000)
  if (!general.ok) {
    return opJson(null, { error: 'rate limit exceeded' }, 429, { 'Retry-After': String(general.retryAfter) })
  }

  const matched = []
  for (const rule of RULES) {
    const m = rule.re.exec(path)
    if (m) matched.push({ rule, m })
  }
  if (matched.length === 0) return opJson(null, { error: 'not found' }, 404)

  const hit = matched.find(({ rule }) => Object.prototype.hasOwnProperty.call(rule.methods, method))
  if (!hit) {
    const allowed = [...new Set(matched.flatMap(({ rule }) => Object.keys(rule.methods)))].sort()
    return opJson(null, { error: 'method not allowed' }, 405, { Allow: allowed.join(', ') })
  }

  // 写操作：同源校验（X-Requested-With 或 Origin/Referer 同站）+ 基本限流。
  if (method !== 'GET' && method !== 'HEAD') {
    if (!isSameSiteWrite(request, url)) {
      return opJson(null, { error: 'cross-origin request blocked' }, 403)
    }
    const writeLimit = rateLimit(`op:write:${ip}`, 240, 60_000)
    if (!writeLimit.ok) {
      return opJson(null, { error: 'rate limit exceeded' }, 429, { 'Retry-After': String(writeLimit.retryAfter) })
    }
  }

  let auth = null
  if (hit.rule.auth !== false) {
    auth = await requireOperator(request, env.DB)
    if (!auth) return opJson(null, { error: 'unauthorized' }, 401)
  }

  try {
    return await hit.rule.methods[method](request, env, url, auth, hit.m)
  } catch (err) {
    if (err instanceof HttpError) return opJson(auth, { error: err.message }, err.status)
    throw err
  }
}
