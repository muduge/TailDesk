// 图片验证码：服务端生成 PNG 位图 + AES-GCM 加密的无状态令牌。
//
// 为什么用 PNG 而不是 SVG：SVG 里的文字就是字符串节点，脚本 fetch 一下就能直接读出答案；
// PNG 是像素位图，要拿到答案必须走 OCR，脚本爆破的成本因此大幅上升。
//
// 实现全部手写、零依赖：
//   * 字模：内置 5×7 点阵字体（A-Z 去掉 I/O，0-9 去掉 0/1，共 32 个字符）。
//   * 绘制：点阵按 4~5 倍放大，每个字符随机旋转（-25°~25°）、随机字号/位置/颜色，
//     最近邻采样 —— 边缘是硬像素，OCR 更难。
//   * 干扰：3~5 条正弦曲线 + 若干噪点 + 浅色底噪点。
//   * PNG：8 位 RGBA，手写 IHDR/IDAT/IEND + CRC32；IDAT 用 CompressionStream('deflate')
//     做 zlib 压缩（Workers 与 Node 18+ 都支持），运行时没有该 API 时退回 stored block。
//   * 令牌：AES-256-GCM 加密 `code|exp|nonce`，密钥 = SHA-256('taildesk-captcha-v1|' + CAPTCHA_SECRET)。
//     只做 HMAC 签名不行 —— 答案明文放在令牌里，攻击者 base64 一解就知道了，所以必须加密。
//     令牌 3 分钟过期；另用进程内小集合做一次性的 best-effort 去重（多 isolate 下不保证）。
//
// 注意：本模块不打印、也不返回密钥；code 只在 Worker 内部（生成与校验）流转。

import { base64ToBytes, bytesToBase64 } from './auth.js'

export const CAPTCHA_LEN = 5
export const CAPTCHA_TTL_MS = 3 * 60 * 1000
// 字符集：去掉容易看错的 0 O 1 I l。
export const CAPTCHA_ALPHABET = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789'

const CANVAS_W = 160
const CANVAS_H = 56
const encoder = new TextEncoder()
const decoder = new TextDecoder()

// 5×7 点阵字模：每行 5 列，'#' 为实心。行数固定 7 行。
const FONT = {
  A: '.###./#...#/#...#/#####/#...#/#...#/#...#',
  B: '####./#...#/#...#/####./#...#/#...#/####.',
  C: '.###./#...#/#..../#..../#..../#...#/.###.',
  D: '###../#..#./#...#/#...#/#...#/#..#./###..',
  E: '#####/#..../#..../####./#..../#..../#####',
  F: '#####/#..../#..../####./#..../#..../#....',
  G: '.###./#...#/#..../#.###/#...#/#...#/.###.',
  H: '#...#/#...#/#...#/#####/#...#/#...#/#...#',
  J: '..###/...#./...#./...#./...#./#..#./.##..',
  K: '#...#/#..#./#.#../##.../#.#../#..#./#...#',
  L: '#..../#..../#..../#..../#..../#..../#####',
  M: '#...#/##.##/#.#.#/#.#.#/#...#/#...#/#...#',
  N: '#...#/#...#/##..#/#.#.#/#..##/#...#/#...#',
  P: '####./#...#/#...#/####./#..../#..../#....',
  Q: '.###./#...#/#...#/#...#/#.#.#/#..#./.##.#',
  R: '####./#...#/#...#/####./#.#../#..#./#...#',
  S: '.####/#..../#..../.###./....#/....#/####.',
  T: '#####/..#../..#../..#../..#../..#../..#..',
  U: '#...#/#...#/#...#/#...#/#...#/#...#/.###.',
  V: '#...#/#...#/#...#/#...#/#...#/.#.#./..#..',
  W: '#...#/#...#/#...#/#.#.#/#.#.#/##.##/#...#',
  X: '#...#/#...#/.#.#./..#../.#.#./#...#/#...#',
  Y: '#...#/#...#/.#.#./..#../..#../..#../..#..',
  Z: '#####/....#/...#./..#../.#.../#..../#####',
  2: '.###./#...#/....#/...#./..#../.#.../#####',
  3: '####./....#/....#/.###./....#/....#/####.',
  4: '...#./..##./.#.#./#..#./#####/...#./...#.',
  5: '#####/#..../####./....#/....#/#...#/.###.',
  6: '..##./.#.../#..../####./#...#/#...#/.###.',
  7: '#####/....#/...#./..#../.#.../.#.../.#...',
  8: '.###./#...#/#...#/.###./#...#/#...#/.###.',
  9: '.###./#...#/#...#/.####/....#/...#./.##..',
}

// 字符颜色：深灰 + 品牌金，都是白底上对比度足够的深色。
const INK_COLORS = [
  [42, 36, 24],
  [58, 50, 38],
  [91, 74, 42],
  [138, 106, 31],
  [184, 134, 11],
  [66, 52, 30],
]
const NOISE_COLORS = [
  [214, 205, 186],
  [203, 192, 170],
  [226, 216, 196],
  [186, 172, 146],
]

// ---------------------------------------------------------------------------
// 随机数（验证码不涉及机密，Math.random 足够；令牌 nonce/iv 用 CSPRNG）
// ---------------------------------------------------------------------------

function pick(list) {
  return list[Math.floor(Math.random() * list.length)]
}

// 用 CSPRNG 取字符；丢弃超过 256 的尾部余数，避免取模偏差。
function randomCode(len = CAPTCHA_LEN) {
  const limit = 256 - (256 % CAPTCHA_ALPHABET.length)
  let out = ''
  const buf = new Uint8Array(len * 2)
  while (out.length < len) {
    crypto.getRandomValues(buf)
    for (const b of buf) {
      if (b >= limit) continue
      out += CAPTCHA_ALPHABET[b % CAPTCHA_ALPHABET.length]
      if (out.length === len) break
    }
  }
  return out
}

// ---------------------------------------------------------------------------
// 位图绘制
// ---------------------------------------------------------------------------

function newCanvas() {
  const data = new Uint8Array(CANVAS_W * CANVAS_H * 4)
  for (let y = 0; y < CANVAS_H; y++) {
    // 极浅的竖向渐变，避免纯白死板（仍是浅底，不影响识别）。
    const shade = 253 + Math.round((y / CANVAS_H) * 2)
    for (let x = 0; x < CANVAS_W; x++) {
      const i = (y * CANVAS_W + x) * 4
      data[i] = 255
      data[i + 1] = shade
      data[i + 2] = shade - 4
      data[i + 3] = 255
    }
  }
  return { w: CANVAS_W, h: CANVAS_H, data }
}

function setPx(canvas, x, y, rgb) {
  if (x < 0 || y < 0 || x >= canvas.w || y >= canvas.h) return
  const i = (y * canvas.w + x) * 4
  canvas.data[i] = rgb[0]
  canvas.data[i + 1] = rgb[1]
  canvas.data[i + 2] = rgb[2]
  canvas.data[i + 3] = 255
}

function drawLine(canvas, x0, y0, x1, y1, rgb) {
  // Bresenham：1px 实线，够用了。
  let x = x0
  let y = y0
  const dx = Math.abs(x1 - x0)
  const dy = Math.abs(y1 - y0)
  const sx = x0 < x1 ? 1 : -1
  const sy = y0 < y1 ? 1 : -1
  let err = dx - dy
  for (let guard = 0; guard < 4000; guard++) {
    setPx(canvas, x, y, rgb)
    if (x === x1 && y === y1) break
    const e2 = err * 2
    if (e2 > -dy) {
      err -= dy
      x += sx
    }
    if (e2 < dx) {
      err += dx
      y += sy
    }
  }
}

// 按位图放大绘制一个字符：围绕中心反向旋转做最近邻采样。
function drawGlyph(canvas, glyph, cx, cy, scale, angle, rgb) {
  const cos = Math.cos(angle)
  const sin = Math.sin(angle)
  const radius = Math.ceil(Math.hypot((scale * 5) / 2, (scale * 7) / 2)) + 1
  for (let dy = -radius; dy <= radius; dy++) {
    for (let dx = -radius; dx <= radius; dx++) {
      // 把目标像素反向旋转回字符本地坐标。
      const lx = dx * cos + dy * sin
      const ly = -dx * sin + dy * cos
      const gx = Math.floor(lx / scale + 2.5)
      const gy = Math.floor(ly / scale + 3.5)
      if (gx < 0 || gx > 4 || gy < 0 || gy > 6) continue
      if (glyph[gy].charAt(gx) !== '#') continue
      setPx(canvas, cx + dx, cy + dy, rgb)
    }
  }
}

// 干扰曲线：正弦 + 轻微斜率的随机曲线，3~5 条。
function drawCurve(canvas, rgb) {
  const yBase = Math.random() * canvas.h
  const amp = 5 + Math.random() * 13
  const freq = ((0.5 + Math.random() * 1.5) * Math.PI * 2) / canvas.w
  const phase = Math.random() * Math.PI * 2
  const slope = (Math.random() - 0.5) * 0.4
  let prevX = 0
  let prevY = Math.round(yBase + Math.sin(phase) * amp)
  for (let x = 1; x < canvas.w; x++) {
    const y = Math.round(yBase + Math.sin(x * freq + phase) * amp + x * slope)
    drawLine(canvas, prevX, prevY, x, y, rgb)
    prevX = x
    prevY = y
  }
}

function renderBitmap(code) {
  const canvas = newCanvas()
  const chars = String(code).split('')
  const cellW = Math.floor((canvas.w - 12) / chars.length)
  const leftPad = Math.floor((canvas.w - cellW * chars.length) / 2)

  chars.forEach((ch, index) => {
    // 字模按 '/' 拆成 7 行，每行 5 个字符（'#' 实心、'.' 空）。
    const glyph = (FONT[ch] || FONT[8]).split('/')
    // 字号随机：多数 4 倍（20×28），少数 5 倍（25×35）；5 倍时角度收窄，避免相邻字符糊在一起。
    const big = Math.random() < 0.3
    const scale = big ? 5 : 4
    const cx = leftPad + cellW * index + Math.round(cellW / 2)
    const cy = Math.round(canvas.h / 2 + (Math.random() - 0.5) * 6)
    // -25° ~ 25°（大字收窄到 ±14°，免得相邻字符互相压住）
    const span = big ? 14 : 25
    const angle = ((Math.random() * span * 2 - span) * Math.PI) / 180
    drawGlyph(canvas, glyph, cx, cy, scale, angle, pick(INK_COLORS))
  })

  // 干扰曲线压在字符上面（先画字后画线，曲线才会真的遮挡笔画）。
  const curves = 3 + Math.floor(Math.random() * 3) // 3~5
  for (let i = 0; i < curves; i++) drawCurve(canvas, pick(NOISE_COLORS))

  // 前景噪点
  for (let i = 0; i < 90; i++) {
    setPx(canvas, Math.floor(Math.random() * canvas.w), Math.floor(Math.random() * canvas.h), pick(NOISE_COLORS))
  }
  return canvas
}

// ---------------------------------------------------------------------------
// PNG 编码（IHDR / IDAT / IEND + CRC32）
// ---------------------------------------------------------------------------

const CRC_TABLE = (() => {
  const table = new Uint32Array(256)
  for (let n = 0; n < 256; n++) {
    let c = n
    for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1
    table[n] = c >>> 0
  }
  return table
})()

function crc32(bytes) {
  let c = 0xffffffff
  for (let i = 0; i < bytes.length; i++) c = CRC_TABLE[(c ^ bytes[i]) & 0xff] ^ (c >>> 8)
  return (c ^ 0xffffffff) >>> 0
}

function adler32(bytes) {
  let a = 1
  let b = 0
  for (let i = 0; i < bytes.length; i++) {
    a = (a + bytes[i]) % 65521
    b = (b + a) % 65521
  }
  return ((b << 16) | a) >>> 0
}

// 无压缩的 zlib 流（stored block）：CompressionStream 不可用时的兜底。
function storedZlib(bytes) {
  const MAX = 65535
  const blocks = Math.max(1, Math.ceil(bytes.length / MAX))
  const out = new Uint8Array(2 + blocks * 5 + bytes.length + 4)
  let p = 0
  out[p++] = 0x78 // CMF：deflate，32K 窗口
  out[p++] = 0x01 // FLG：无字典、最快压缩级别
  for (let i = 0; i < blocks; i++) {
    const start = i * MAX
    const len = Math.min(MAX, bytes.length - start)
    out[p++] = i === blocks - 1 ? 0x01 : 0x00 // BFINAL + BTYPE=00(stored)
    out[p++] = len & 0xff
    out[p++] = (len >>> 8) & 0xff
    const nlen = ~len & 0xffff
    out[p++] = nlen & 0xff
    out[p++] = (nlen >>> 8) & 0xff
    out.set(bytes.subarray(start, start + len), p)
    p += len
  }
  const sum = adler32(bytes)
  out[p++] = (sum >>> 24) & 0xff
  out[p++] = (sum >>> 16) & 0xff
  out[p++] = (sum >>> 8) & 0xff
  out[p++] = sum & 0xff
  return out
}

async function deflateZlib(bytes) {
  if (typeof CompressionStream === 'function') {
    try {
      const stream = new CompressionStream('deflate')
      // 先挂上读取端，避免写入端被背压卡住。
      const reading = new Response(stream.readable).arrayBuffer()
      const writer = stream.writable.getWriter()
      await writer.write(bytes)
      await writer.close()
      return new Uint8Array(await reading)
    } catch (err) {
      console.error('[taildesk-cloud] captcha deflate failed, fallback:', (err && err.message) || String(err))
    }
  }
  return storedZlib(bytes)
}

function pngChunk(type, data) {
  const out = new Uint8Array(12 + data.length)
  const view = new DataView(out.buffer)
  view.setUint32(0, data.length)
  for (let i = 0; i < 4; i++) out[4 + i] = type.charCodeAt(i)
  out.set(data, 8)
  view.setUint32(8 + data.length, crc32(out.subarray(4, 8 + data.length)))
  return out
}

async function encodePng(canvas) {
  const { w, h, data } = canvas
  const stride = 1 + w * 4
  const raw = new Uint8Array(h * stride)
  for (let y = 0; y < h; y++) {
    raw[y * stride] = 0 // 每行 filter=None
    raw.set(data.subarray(y * w * 4, (y + 1) * w * 4), y * stride + 1)
  }
  const idat = await deflateZlib(raw)

  const ihdr = new Uint8Array(13)
  const iv = new DataView(ihdr.buffer)
  iv.setUint32(0, w)
  iv.setUint32(4, h)
  ihdr[8] = 8 // bit depth
  ihdr[9] = 6 // color type: RGBA
  ihdr[10] = 0 // compression
  ihdr[11] = 0 // filter
  ihdr[12] = 0 // interlace

  const signature = new Uint8Array([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])
  const parts = [
    signature,
    pngChunk('IHDR', ihdr),
    pngChunk('IDAT', idat),
    pngChunk('IEND', new Uint8Array(0)),
  ]
  const total = parts.reduce((sum, part) => sum + part.length, 0)
  const png = new Uint8Array(total)
  let offset = 0
  for (const part of parts) {
    png.set(part, offset)
    offset += part.length
  }
  return png
}

// ---------------------------------------------------------------------------
// 无状态令牌（AES-256-GCM）
// ---------------------------------------------------------------------------

function toB64Url(bytes) {
  return bytesToBase64(bytes).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '')
}

function fromB64Url(text) {
  const normalized = String(text).replace(/-/g, '+').replace(/_/g, '/')
  const pad = normalized.length % 4 ? '='.repeat(4 - (normalized.length % 4)) : ''
  return base64ToBytes(normalized + pad)
}

function concatBytes(a, b) {
  const out = new Uint8Array(a.length + b.length)
  out.set(a, 0)
  out.set(b, a.length)
  return out
}

let cachedKey = null
let cachedSecret = ''

async function captchaKey(env) {
  const secret = String((env && env.CAPTCHA_SECRET) || '')
  if (!secret || secret.length < 16) return null
  if (cachedKey && cachedSecret === secret) return cachedKey
  const digest = await crypto.subtle.digest('SHA-256', encoder.encode(`taildesk-captcha-v1|${secret}`))
  cachedKey = await crypto.subtle.importKey('raw', digest, { name: 'AES-GCM' }, false, ['encrypt', 'decrypt'])
  cachedSecret = secret
  return cachedKey
}

// 已用令牌（一次性校验的 best-effort 实现；多 isolate 下可能重复放行，靠 3 分钟短过期兜底）。
const usedTokens = new Map()
const USED_LIMIT = 4096

function rememberUsed(token, exp) {
  const now = Date.now()
  if (usedTokens.size >= USED_LIMIT) {
    for (const [key, value] of usedTokens) {
      if (value <= now) usedTokens.delete(key)
    }
    if (usedTokens.size >= USED_LIMIT) usedTokens.clear()
  }
  usedTokens.set(token, exp)
}

// ---------------------------------------------------------------------------
// 对外接口
// ---------------------------------------------------------------------------

// 生成一张验证码：返回 { code, token, png, expiresAt }。code 只留在 Worker 内部。
export async function generateCaptcha(env, now = Date.now()) {
  const key = await captchaKey(env)
  if (!key) throw new Error('CAPTCHA_SECRET 未配置')
  const code = randomCode()
  const expiresAt = now + CAPTCHA_TTL_MS
  const nonce = toB64Url(crypto.getRandomValues(new Uint8Array(8)))
  const iv = crypto.getRandomValues(new Uint8Array(12))
  const plaintext = encoder.encode(`${code}|${expiresAt}|${nonce}`)
  const cipher = new Uint8Array(await crypto.subtle.encrypt({ name: 'AES-GCM', iv }, key, plaintext))
  const token = toB64Url(concatBytes(iv, cipher))
  const png = await encodePng(renderBitmap(code))
  return { code, token, png, expiresAt }
}

// 校验：返回 { ok, reason }，reason ∈ missing / malformed / expired / mismatch / reused / misconfigured。
export async function verifyCaptcha(env, rawCode, rawToken, now = Date.now()) {
  const key = await captchaKey(env)
  if (!key) return { ok: false, reason: 'misconfigured' }
  const token = typeof rawToken === 'string' ? rawToken.trim() : ''
  if (!token) return { ok: false, reason: 'missing' }
  const input = typeof rawCode === 'string' ? rawCode.replace(/\s+/g, '').toUpperCase() : ''
  if (!input) return { ok: false, reason: 'missing' }
  if (input.length < 4 || input.length > 6) return { ok: false, reason: 'mismatch' }

  let bytes
  try {
    bytes = fromB64Url(token)
  } catch {
    return { ok: false, reason: 'malformed' }
  }
  if (!bytes || bytes.length < 12 + 16 + 1) return { ok: false, reason: 'malformed' }
  const iv = bytes.subarray(0, 12)
  const cipher = bytes.subarray(12)

  let plain
  try {
    plain = decoder.decode(await crypto.subtle.decrypt({ name: 'AES-GCM', iv }, key, cipher))
  } catch {
    // 解密失败 = 令牌被篡改或不是本服务签发。
    return { ok: false, reason: 'malformed' }
  }
  const parts = plain.split('|')
  if (parts.length !== 3) return { ok: false, reason: 'malformed' }
  const [code, expRaw] = parts
  const exp = Number(expRaw)
  if (!Number.isFinite(exp) || exp <= 0) return { ok: false, reason: 'malformed' }
  if (now > exp) return { ok: false, reason: 'expired' }
  if (usedTokens.has(token)) return { ok: false, reason: 'reused' }
  if (code.length !== input.length || code.toUpperCase() !== input) return { ok: false, reason: 'mismatch' }
  rememberUsed(token, exp)
  return { ok: true, reason: '' }
}
