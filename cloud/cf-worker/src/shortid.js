// 短 ID：9 位数字 ↔ 完整 tailcat 地址（tc...）。
//
//   POST /api/shortid/claim     需登录（Bearer）。同一 address 永远返回同一个 short_id；
//                               同一账号重复上报幂等（只刷新 name/platform/last_seen）。
//                               每账号每小时最多 60 次（按 op_audit_log 里的 claim/rebind 记录计数）。
//   GET  /api/shortid/resolve   公开。id 允许空格/连字符，规范化后必须是 9 位数字。
//                               只返回 short_id/address/name/platform，绝不返回账号等敏感字段。
//                               Cache-Control: public, max-age=60；每 IP 每分钟 60 次内存限流。

import { HttpError, json, readJsonBody, requireAuth } from './auth.js'
import { clientIp, rateLimit } from './ratelimit.js'

const CLAIM_LIMIT_PER_HOUR = 60
const RESOLVE_LIMIT_PER_MINUTE = 60
const SHORT_ID_RE = /^\d{9}$/
const PLATFORM_RE = /^[a-z0-9_-]{0,32}$/

export function normalizeShortId(raw) {
  const norm = String(raw ?? '').replace(/[\s-]+/g, '')
  return SHORT_ID_RE.test(norm) ? norm : null
}

export function normalizeAddress(raw) {
  if (typeof raw !== 'string') return null
  const address = raw.trim()
  if (address.length < 20 || address.length > 2000) return null
  if (!address.startsWith('tc')) return null
  // 不允许空白/控制字符混入地址。
  if (/[\s\u0000-\u001f\u007f]/.test(address)) return null
  return address
}

function normalizeName(raw) {
  if (raw === undefined || raw === null) return ''
  if (typeof raw !== 'string') return null
  const name = raw.trim()
  if (name.length > 128) return null
  return name
}

function normalizePlatform(raw) {
  if (raw === undefined || raw === null) return ''
  if (typeof raw !== 'string') return null
  const platform = raw.trim().toLowerCase()
  if (!PLATFORM_RE.test(platform)) return null
  return platform
}

function requestMeta(request) {
  return {
    ip: clientIp(request),
    ua: String(request.headers.get('User-Agent') || '').slice(0, 256),
  }
}

async function auditShortId(env, request, actor, action, shortId, detail) {
  const { ip, ua } = requestMeta(request)
  try {
    await env.DB.prepare(
      `INSERT INTO op_audit_log (actor, action, target_type, target_id, detail, ip, ua, created_at)
       VALUES (?, ?, 'short_id', ?, ?, ?, ?, ?)`,
    )
      .bind(actor, action, shortId, JSON.stringify(detail), ip, ua, Date.now())
      .run()
  } catch (err) {
    console.error('[taildesk-cloud] shortid audit failed:', (err && err.message) || String(err))
  }
}

// CSPRNG 生成 9 位数字，首位 1-9（100000000..999999999），拒绝采样消除模偏差。
function randomShortId() {
  const range = 900_000_000
  const limit = 0x100000000 - (0x100000000 % range)
  const buf = new Uint32Array(1)
  for (;;) {
    crypto.getRandomValues(buf)
    if (buf[0] < limit) return String(100_000_000 + (buf[0] % range))
  }
}

// POST /api/shortid/claim {address, name?, platform?} → {short_id, address}
export async function claimShortId(request, env) {
  const auth = await requireAuth(request, env.DB)
  if (!auth) throw new HttpError(401, 'unauthorized')

  const body = await readJsonBody(request)
  const address = normalizeAddress(body.address)
  if (!address) throw new HttpError(400, 'invalid address')
  const name = normalizeName(body.name)
  if (name === null) throw new HttpError(400, 'invalid name')
  const platform = normalizePlatform(body.platform)
  if (platform === null) throw new HttpError(400, 'invalid platform')

  const db = env.DB
  const now = Date.now()
  const hourAgo = now - 60 * 60 * 1000

  // 每账号每滚动小时最多 60 次 claim（含幂等重复上报）。
  const usedRow = await db
    .prepare(
      "SELECT COUNT(*) AS c FROM op_audit_log WHERE actor = ? AND action IN ('shortid.claim', 'shortid.rebind') AND created_at > ?",
    )
    .bind(auth.username, hourAgo)
    .first()
  if (Number(usedRow?.c || 0) >= CLAIM_LIMIT_PER_HOUR) {
    const res = json({ error: 'rate limit exceeded' }, 429)
    res.headers.set('Retry-After', '3600')
    return res
  }

  const existing = await db
    .prepare('SELECT short_id, owner FROM short_ids WHERE address = ?')
    .bind(address)
    .first()

  if (existing) {
    const previousOwner = String(existing.owner || '')
    const rebind = previousOwner !== auth.username
    await db
      .prepare(
        'UPDATE short_ids SET name = ?, platform = ?, owner = ?, last_seen = ?, updated_at = ? WHERE short_id = ?',
      )
      .bind(name, platform, auth.username, now, now, existing.short_id)
      .run()
    await auditShortId(env, request, auth.username, rebind ? 'shortid.rebind' : 'shortid.claim', existing.short_id, {
      platform,
      name,
      ...(rebind ? { from: previousOwner, to: auth.username } : {}),
    })
    return json({ short_id: existing.short_id, address })
  }

  // 同一账号下、同一台设备（名称 + 平台相同）换了 tailcat 地址：沿用原来的短 ID，
  // 把那条记录的 address 更新成新地址。这样旧短 ID（0.8 等老客户端、旧二维码）
  // 仍能解析到新地址，不用重新领短 ID。
  // 名称是通用占位（Android 的 localhost 等）时不做，避免同名设备互相抢短 ID。
  const nameKey = String(name || '').trim().toLowerCase()
  if (nameKey && nameKey !== 'localhost' && nameKey !== 'taildesk') {
    const sameDevice = await db
      .prepare(
        `SELECT short_id FROM short_ids
         WHERE owner = ? AND lower(trim(name)) = ? AND lower(trim(platform)) = ?
         ORDER BY updated_at DESC LIMIT 1`,
      )
      .bind(auth.username, nameKey, platform)
      .first()
    if (sameDevice && sameDevice.short_id) {
      await db
        .prepare(
          'UPDATE short_ids SET address = ?, name = ?, platform = ?, last_seen = ?, updated_at = ? WHERE short_id = ?',
        )
        .bind(address, name, platform, now, now, sameDevice.short_id)
        .run()
      await auditShortId(env, request, auth.username, 'shortid.rebind', sameDevice.short_id, {
        platform,
        name,
        addressChanged: true,
      })
      return json({ short_id: sameDevice.short_id, address })
    }
  }

  // 新地址：生成 9 位数字并查重，主键冲突时重试；并发同地址由 address UNIQUE 兜底。
  for (let attempt = 0; attempt < 10; attempt++) {
    const candidate = randomShortId()
    const taken = await db
      .prepare('SELECT 1 AS x FROM short_ids WHERE short_id = ?')
      .bind(candidate)
      .first()
    if (taken) continue
    try {
      await db
        .prepare(
          `INSERT INTO short_ids (short_id, address, name, platform, owner, created_at, updated_at, last_seen)
           VALUES (?, ?, ?, ?, ?, ?, ?, ?)`,
        )
        .bind(candidate, address, name, platform, auth.username, now, now, now)
        .run()
    } catch (err) {
      if (!/unique|constraint/i.test(String((err && err.message) || err))) throw err
      const raced = await db
        .prepare('SELECT short_id FROM short_ids WHERE address = ?')
        .bind(address)
        .first()
      if (raced) {
        await db
          .prepare('UPDATE short_ids SET name = ?, platform = ?, last_seen = ?, updated_at = ? WHERE short_id = ?')
          .bind(name, platform, now, now, raced.short_id)
          .run()
        await auditShortId(env, request, auth.username, 'shortid.claim', raced.short_id, { platform, name })
        return json({ short_id: raced.short_id, address })
      }
      continue
    }
    await auditShortId(env, request, auth.username, 'shortid.claim', candidate, { platform, name })
    return json({ short_id: candidate, address })
  }
  throw new HttpError(503, 'could not allocate short id')
}

// GET /api/shortid/resolve?id=541579947（公开）
export async function resolveShortId(request, env, url) {
  const ip = clientIp(request)
  const rl = rateLimit(`shortid-resolve:${ip}`, RESOLVE_LIMIT_PER_MINUTE, 60_000)
  if (!rl.ok) {
    const res = json({ error: 'rate limit exceeded' }, 429)
    res.headers.set('Retry-After', String(rl.retryAfter))
    return res
  }

  const id = normalizeShortId(url.searchParams.get('id'))
  if (!id) throw new HttpError(400, 'bad id')
  if (!env || !env.DB) throw new HttpError(503, 'database not configured')

  const row = await env.DB
    .prepare('SELECT short_id, address, name, platform, owner FROM short_ids WHERE short_id = ?')
    .bind(id)
    .first()
  if (!row) return json({ error: 'not found' }, 404)

  // 同一台设备换 tailcat 地址后会留下多条短 ID；旧短 ID 解析时返回该设备
  // （同账号 + 同名 + 同平台）最新那条的地址，避免老客户端/旧二维码连到已失效的旧地址。
  let address = row.address
  const nameKey = String(row.name || '').trim().toLowerCase()
  if (nameKey && nameKey !== 'localhost' && nameKey !== 'taildesk' && row.owner) {
    const latest = await env.DB
      .prepare(
        `SELECT address FROM short_ids
         WHERE owner = ? AND lower(trim(name)) = ? AND lower(trim(platform)) = ?
         ORDER BY updated_at DESC LIMIT 1`,
      )
      .bind(row.owner, nameKey, String(row.platform || '').toLowerCase())
      .first()
    if (latest && latest.address) address = latest.address
  }

  const res = json({
    short_id: row.short_id,
    address,
    name: row.name || '',
    platform: row.platform || '',
  })
  res.headers.set('Cache-Control', 'public, max-age=60')
  return res
}
