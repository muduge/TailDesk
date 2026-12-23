// TOTP（RFC 6238 / RFC 4226）：纯 JS + WebCrypto，无第三方依赖。
//
//   * HMAC-SHA1，6 位数字，30 秒步长，验证允许前后各 1 个步长（±30s）。
//   * secret 为 20 字节随机数，base32 编码（大写、无 padding）。
//   * base32 编解码、动态截断、常量时间比较均自己实现。
//   * 本模块只导出纯函数（不依赖 DB / HTTP），方便测试直接 import 固定向量。

const BASE32_ALPHABET = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567'
const SECRET_BYTES = 20
const PERIOD_SECONDS = 30
const DIGITS = 6
const WINDOW = 1
const encoder = new TextEncoder()

// base32 编码（大写、无 padding）。
export function base32Encode(bytes) {
  let bits = 0
  let value = 0
  let out = ''
  for (const b of bytes) {
    value = (value << 8) | b
    bits += 8
    while (bits >= 5) {
      out += BASE32_ALPHABET[(value >>> (bits - 5)) & 31]
      bits -= 5
    }
  }
  if (bits > 0) out += BASE32_ALPHABET[(value << (5 - bits)) & 31]
  return out
}

// base32 解码（忽略大小写、空格和末尾 padding；含非法字符返回 null）。
export function base32Decode(text) {
  if (typeof text !== 'string') return null
  const clean = text.toUpperCase().replace(/\s+/g, '').replace(/=+$/, '')
  if (!clean) return null
  let bits = 0
  let value = 0
  const out = []
  for (const ch of clean) {
    const idx = BASE32_ALPHABET.indexOf(ch)
    if (idx === -1) return null
    value = (value << 5) | idx
    bits += 5
    if (bits >= 8) {
      out.push((value >>> (bits - 8)) & 0xff)
      bits -= 8
    }
  }
  return new Uint8Array(out)
}

// 20 字节随机 secret → base32（32 个字符，无 padding）。
export function generateTotpSecret() {
  return base32Encode(crypto.getRandomValues(new Uint8Array(SECRET_BYTES)))
}

// 等长字符串的常量时间比较（自己做简单循环，不提前返回）。
export function constantTimeEqual(a, b) {
  if (typeof a !== 'string' || typeof b !== 'string' || a.length !== b.length) return false
  let diff = 0
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i)
  return diff === 0
}

// 8 字节大端计数器。
function counterToBytes(counter) {
  const bytes = new Uint8Array(8)
  let n = BigInt(counter)
  for (let i = 7; i >= 0; i--) {
    bytes[i] = Number(n & 0xffn)
    n >>= 8n
  }
  return bytes
}

async function hmacSha1(keyBytes, messageBytes) {
  const key = await crypto.subtle.importKey(
    'raw',
    keyBytes,
    { name: 'HMAC', hash: 'SHA-1' },
    false,
    ['sign'],
  )
  const signature = await crypto.subtle.sign('HMAC', key, messageBytes)
  return new Uint8Array(signature)
}

// HOTP：HMAC-SHA1 + 动态截断，返回 6 位数字字符串。secret 可以是 base32 字符串或 Uint8Array。
export async function hotp(secret, counter) {
  const keyBytes = typeof secret === 'string' ? base32Decode(secret) : secret
  if (!keyBytes || keyBytes.length === 0) return null
  if (!Number.isInteger(counter) || counter < 0) return null
  const mac = await hmacSha1(keyBytes, counterToBytes(counter))
  const offset = mac[mac.length - 1] & 0x0f
  const binary =
    ((mac[offset] & 0x7f) << 24) |
    (mac[offset + 1] << 16) |
    (mac[offset + 2] << 8) |
    mac[offset + 3]
  return String(binary % 10 ** DIGITS).padStart(DIGITS, '0')
}

// 指定时刻（毫秒）的 TOTP code。
export async function totpCode(secret, { now = Date.now() } = {}) {
  const counter = Math.floor(now / 1000 / PERIOD_SECONDS)
  return hotp(secret, counter)
}

// 校验 code：必须是 6 位数字字符串；允许前后各 1 个步长窗口；常量时间比较。
export async function verifyTotp(secret, code, options) {
  return (await matchTotpStep(secret, code, options)) !== null
}

// 返回匹配的 TOTP 时间步（counter），不匹配返回 null。
// 调用方可记录 last_step 来防止同一个验证码在窗口期内被重放。
export async function matchTotpStep(
  secret,
  code,
  { now = Date.now(), window = WINDOW } = {},
) {
  if (typeof code !== 'string' || !/^\d{6}$/.test(code)) return null
  if (typeof secret !== 'string' || !secret) return null
  if (base32Decode(secret) === null) return null
  const current = Math.floor(now / 1000 / PERIOD_SECONDS)
  for (let delta = -window; delta <= window; delta++) {
    const counter = current + delta
    if (counter < 0) continue
    const expected = await hotp(secret, counter)
    if (expected !== null && constantTimeEqual(expected, code)) return counter
  }
  return null
}

// otpauth URI（用户名做 URL 编码）。
export function buildOtpauthUri(username, secret) {
  const label = `TailDesk:${encodeURIComponent(String(username))}`
  return (
    `otpauth://totp/${label}?secret=${secret}` +
    `&issuer=TailDesk&algorithm=SHA1&digits=${DIGITS}&period=${PERIOD_SECONDS}`
  )
}
