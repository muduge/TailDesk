// 账号与会话：注册、登录、登出、me。
// 同时导出各路由模块共用的 HTTP / JSON / 鉴权辅助函数（json、error、HttpError、
// readJsonBody、requireAuth）。
//
// 实现要点：
//   * 密码：PBKDF2-SHA256，100000 次迭代（Workers WebCrypto 的硬上限就是 100000，
//     超过会直接抛错，不是降级），16 字节随机盐，salt 与派生结果都用 base64 存库。
//   * token：32 字节随机数，base64url 编码后只发给客户端；库里只存
//     SHA-256(token) 的小写十六进制（token_hash），明文 token 永不落盘。
//   * 会话 30 天过期（毫秒时间戳），每次鉴权都检查 expires_at > now。
//   * 请求体上限 16KB：先看 Content-Length，读完后再按字节数兜底，超限 413。
//   * TOTP 双因素：登录时若账号已启用 TOTP，必须带正确的 6 位 code；
//     setup/enable/disable 需要 Bearer token。算法实现见 ./totp.js。

import { buildOtpauthUri, generateTotpSecret, matchTotpStep } from './totp.js'

// 校验 TOTP 且保证同一个时间步只能成功一次（防重放）。
// 原子更新：只有 last_step < step 时才写入并返回 changes=1。
async function verifyTotpOnce(db, username, secret, code) {
  const step = await matchTotpStep(String(secret || ''), code)
  if (step === null) return false
  const result = await db
    .prepare(
      'UPDATE td_accounts SET totp_last_step = ? WHERE username = ? AND (totp_last_step IS NULL OR totp_last_step < ?)',
    )
    .bind(step, username, step)
    .run()
  return Number(result?.meta?.changes || 0) === 1
}

export const PBKDF2_ITERATIONS = 100_000
const PBKDF2_BITS = 256
export const SALT_BYTES = 16
const TOKEN_BYTES = 32
const SESSION_TTL_MS = 30 * 24 * 60 * 60 * 1000
const MAX_BODY_BYTES = 16 * 1024
const USERNAME_RE = /^[A-Za-z0-9_.-]{3,32}$/
const PASSWORD_MIN_LENGTH = 8

const encoder = new TextEncoder()

// ---------------------------------------------------------------------------
// HTTP 辅助：所有响应都是 JSON；CORS 头由 index.js 统一追加。
// ---------------------------------------------------------------------------

export function json(data, status = 200) {
  return new Response(JSON.stringify(data), {
    status,
    headers: {
      'Content-Type': 'application/json; charset=utf-8',
      'Cache-Control': 'no-store',
    },
  })
}

export function error(status, message) {
  return json({ error: message }, status)
}

// 处理函数抛出它，index.js 统一转成 {error} 响应。
export class HttpError extends Error {
  constructor(status, message) {
    super(message)
    this.name = 'HttpError'
    this.status = status
  }
}

// 读 JSON 请求体。读之前先查 Content-Length；分块传输没有该头时，读完再按字节数判断。
// 空 body 视为 {}；非对象（数组、字符串、数字、null）一律 400。
export async function readJsonBody(request) {
  const declared = request.headers.get('Content-Length')
  if (declared !== null && declared !== '') {
    const length = Number(declared)
    if (Number.isFinite(length) && length > MAX_BODY_BYTES) {
      throw new HttpError(413, 'request body too large')
    }
  }
  const raw = await request.text()
  if (encoder.encode(raw).length > MAX_BODY_BYTES) {
    throw new HttpError(413, 'request body too large')
  }
  if (!raw.trim()) return {}
  let parsed
  try {
    parsed = JSON.parse(raw)
  } catch {
    throw new HttpError(400, 'invalid JSON body')
  }
  if (parsed === null || typeof parsed !== 'object' || Array.isArray(parsed)) {
    throw new HttpError(400, 'invalid JSON body')
  }
  return parsed
}

// ---------------------------------------------------------------------------
// 编码 / 哈希小工具
// ---------------------------------------------------------------------------

function toHex(bytes) {
  let out = ''
  for (const b of bytes) out += b.toString(16).padStart(2, '0')
  return out
}

export function bytesToBase64(bytes) {
  let binary = ''
  for (const b of bytes) binary += String.fromCharCode(b)
  return btoa(binary)
}

export function base64ToBytes(text) {
  const binary = atob(text)
  const out = new Uint8Array(binary.length)
  for (let i = 0; i < binary.length; i++) out[i] = binary.charCodeAt(i)
  return out
}

// base64url，无 padding（token 用）。
export function bytesToBase64Url(bytes) {
  return bytesToBase64(bytes).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '')
}

// 等长字符串的恒定时间比较，避免逐字节提前返回。
export function timingSafeEqual(a, b) {
  if (typeof a !== 'string' || typeof b !== 'string' || a.length !== b.length) return false
  let diff = 0
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i)
  return diff === 0
}

export async function sha256Hex(text) {
  const digest = await crypto.subtle.digest('SHA-256', encoder.encode(text))
  return toHex(new Uint8Array(digest))
}

export async function hashPassword(password, saltBytes, iterations = PBKDF2_ITERATIONS) {
  const key = await crypto.subtle.importKey('raw', encoder.encode(password), 'PBKDF2', false, [
    'deriveBits',
  ])
  const bits = await crypto.subtle.deriveBits(
    { name: 'PBKDF2', hash: 'SHA-256', salt: saltBytes, iterations },
    key,
    PBKDF2_BITS,
  )
  return bytesToBase64(new Uint8Array(bits))
}

// 32 字节随机 token → base64url 字符串。
export function newToken() {
  return bytesToBase64Url(crypto.getRandomValues(new Uint8Array(TOKEN_BYTES)))
}

// 账号是否被管理后台禁用或软删（op_user_flags 没有记录时视为正常）。
export async function isAccountBlocked(db, username) {
  const flag = await db
    .prepare('SELECT disabled, deleted_at FROM op_user_flags WHERE username = ?')
    .bind(username)
    .first()
  if (!flag) return false
  return Number(flag.disabled) === 1 || flag.deleted_at !== null && flag.deleted_at !== undefined
}

// ---------------------------------------------------------------------------
// 鉴权：Authorization: Bearer <token> → td_sessions 里查 SHA-256(token)
// ---------------------------------------------------------------------------

function bearerToken(request) {
  const header = request.headers.get('Authorization')
  if (!header) return null
  const match = /^Bearer\s+(\S+)$/i.exec(header.trim())
  return match ? match[1] : null
}

// 成功返回 { username, tokenHash }；没带 token、token 不存在或已过期返回 null。
export async function requireAuth(request, db) {
  const token = bearerToken(request)
  if (!token) return null
  const tokenHash = await sha256Hex(token)
  const row = await db
    .prepare('SELECT username, expires_at FROM td_sessions WHERE token_hash = ?')
    .bind(tokenHash)
    .first()
  if (!row) return null
  if (Number(row.expires_at) <= Date.now()) return null
  if (await isAccountBlocked(db, row.username)) return null
  return { username: row.username, tokenHash }
}

// ---------------------------------------------------------------------------
// 路由处理
// ---------------------------------------------------------------------------

// POST /api/register {username, password} → {ok:true}
export async function register(request, env) {
  const body = await readJsonBody(request)
  const { username, password } = body
  if (typeof username !== 'string' || !USERNAME_RE.test(username)) {
    throw new HttpError(400, 'invalid username')
  }
  if (typeof password !== 'string' || password.length < PASSWORD_MIN_LENGTH) {
    throw new HttpError(400, 'invalid password')
  }

  const db = env.DB
  const existing = await db
    .prepare('SELECT username FROM td_accounts WHERE username = ?')
    .bind(username)
    .first()
  if (existing) throw new HttpError(409, 'username exists')

  const salt = crypto.getRandomValues(new Uint8Array(SALT_BYTES))
  const hash = await hashPassword(password, salt)
  try {
    await db
      .prepare(
        "INSERT INTO td_accounts (username, salt, hash, algo, created_at) VALUES (?, ?, ?, 'pbkdf2-sha256', ?)",
      )
      .bind(username, bytesToBase64(salt), hash, Date.now())
      .run()
  } catch (err) {
    // 并发注册同名账号时由主键兜底，仍然回 409。
    if (/unique|constraint/i.test(String(err && err.message))) {
      throw new HttpError(409, 'username exists')
    }
    throw err
  }
  return json({ ok: true })
}

// POST /api/login {username, password, totp?} → {token, username, expires_at}
export async function login(request, env) {
  const body = await readJsonBody(request)
  const { username, password, totp } = body
  // 账号不存在、字段缺失、密码错误统一 401，不泄露是哪一项不对。
  if (typeof username !== 'string' || typeof password !== 'string') {
    throw new HttpError(401, 'invalid username or password')
  }

  const db = env.DB
  const account = await db
    .prepare(
      'SELECT username, salt, hash, totp_secret, totp_enabled FROM td_accounts WHERE username = ?',
    )
    .bind(username)
    .first()
  if (!account) throw new HttpError(401, 'invalid username or password')
  // 被管理后台禁用 / 软删的账号一律按凭据错误处理，不泄露账号状态。
  if (await isAccountBlocked(db, account.username)) {
    throw new HttpError(401, 'invalid username or password')
  }

  let salt
  try {
    salt = base64ToBytes(String(account.salt || ''))
  } catch {
    salt = null
  }
  const computed = salt ? await hashPassword(password, salt) : ''
  if (!salt || !timingSafeEqual(computed, String(account.hash || ''))) {
    throw new HttpError(401, 'invalid username or password')
  }

  // 密码校验通过后，如果账号启用了 TOTP 才校验 code（避免向没有密码的人泄露 TOTP 状态）。
  if (Number(account.totp_enabled) === 1) {
    if (totp === undefined || totp === null || totp === '') {
      return json({ error: 'totp required', totp_required: true }, 401)
    }
    const valid = await verifyTotpOnce(db, account.username, account.totp_secret, totp)
    if (!valid) {
      return json({ error: 'invalid totp code', totp_required: true }, 401)
    }
  }

  const token = newToken()
  const tokenHash = await sha256Hex(token)
  const now = Date.now()
  const expiresAt = now + SESSION_TTL_MS
  await db.prepare('UPDATE td_accounts SET last_login = ? WHERE username = ?').bind(now, account.username).run()
  await db
    .prepare('INSERT INTO td_sessions (token_hash, username, expires_at, created_at) VALUES (?, ?, ?, ?)')
    .bind(tokenHash, account.username, expiresAt, now)
    .run()
  return json({ token, username: account.username, expires_at: expiresAt })
}

// POST /api/logout → {ok:true}（删掉当前 token 对应的那条 session）
export async function logout(request, env) {
  const auth = await requireAuth(request, env.DB)
  if (!auth) throw new HttpError(401, 'unauthorized')
  await env.DB.prepare('DELETE FROM td_sessions WHERE token_hash = ?').bind(auth.tokenHash).run()
  return json({ ok: true })
}

// GET /api/me → {username, totp_enabled}
export async function me(request, env) {
  const auth = await requireAuth(request, env.DB)
  if (!auth) throw new HttpError(401, 'unauthorized')
  const row = await env.DB.prepare('SELECT totp_enabled FROM td_accounts WHERE username = ?')
    .bind(auth.username)
    .first()
  return json({ username: auth.username, totp_enabled: Number(row?.totp_enabled) === 1 })
}

// ---------------------------------------------------------------------------
// TOTP 双因素（全部需要 Bearer token）
// ---------------------------------------------------------------------------

// GET /api/totp/setup → {secret, uri}
// 未启用时生成新 secret 存入 totp_secret（totp_enabled 保持 0），可重复调用覆盖旧值。
export async function totpSetup(request, env) {
  const auth = await requireAuth(request, env.DB)
  if (!auth) throw new HttpError(401, 'unauthorized')
  const row = await env.DB.prepare('SELECT totp_enabled FROM td_accounts WHERE username = ?')
    .bind(auth.username)
    .first()
  if (!row) throw new HttpError(401, 'unauthorized')
  if (Number(row.totp_enabled) === 1) throw new HttpError(409, 'totp already enabled')

  const secret = generateTotpSecret()
  await env.DB.prepare(
    'UPDATE td_accounts SET totp_secret = ?, totp_enabled = 0 WHERE username = ?',
  )
    .bind(secret, auth.username)
    .run()
  return json({ secret, uri: buildOtpauthUri(auth.username, secret) })
}

// POST /api/totp/enable {code} → {ok:true}
export async function totpEnable(request, env) {
  const auth = await requireAuth(request, env.DB)
  if (!auth) throw new HttpError(401, 'unauthorized')
  const body = await readJsonBody(request)
  const row = await env.DB.prepare(
    'SELECT totp_secret, totp_enabled FROM td_accounts WHERE username = ?',
  )
    .bind(auth.username)
    .first()
  if (!row || !row.totp_secret) throw new HttpError(400, 'totp not set up')
  const valid = await verifyTotpOnce(env.DB, auth.username, row.totp_secret, body.code)
  if (!valid) throw new HttpError(400, 'invalid totp code')

  await env.DB.prepare('UPDATE td_accounts SET totp_enabled = 1 WHERE username = ?')
    .bind(auth.username)
    .run()
  return json({ ok: true })
}

// POST /api/totp/disable {code} → {ok:true}
export async function totpDisable(request, env) {
  const auth = await requireAuth(request, env.DB)
  if (!auth) throw new HttpError(401, 'unauthorized')
  const body = await readJsonBody(request)
  const row = await env.DB.prepare(
    'SELECT totp_secret, totp_enabled FROM td_accounts WHERE username = ?',
  )
    .bind(auth.username)
    .first()
  if (!row || Number(row.totp_enabled) !== 1) throw new HttpError(400, 'totp not enabled')
  const valid = await verifyTotpOnce(env.DB, auth.username, row.totp_secret, body.code)
  if (!valid) throw new HttpError(400, 'invalid totp code')

  await env.DB.prepare(
    "UPDATE td_accounts SET totp_secret = '', totp_enabled = 0 WHERE username = ?",
  )
    .bind(auth.username)
    .run()
  return json({ ok: true })
}
