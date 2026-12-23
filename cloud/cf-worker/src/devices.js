// 设备列表 + 心跳：只记录设备元数据和 last_seen，不参与连接建立。
//
//   POST /api/devices {device_id, name?, platform?} → { ok:true }
//     upsert；新设备立即写入，last_seen = now。
//     已有设备只有在距上次写入超过 60 秒时才更新（免费版 D1 每天只有 10 万行写入额度，
//     心跳每 60 秒内最多产生 1 次写；窗口内的 name/platform 变化会等下一次可写时一起落库）。
//   GET  /api/devices → { items:[{device_id, name, platform, last_seen}] }
//     按 last_seen 倒序；同一毫秒时用 device_id 升序保证顺序稳定。
//
// 60 秒节流用一条带 WHERE 的 UPSERT 完成：
//   INSERT ... ON CONFLICT(username, device_id) DO UPDATE SET ... 
//   WHERE excluded.last_seen - td_devices.last_seen > 60000
// 新设备走 INSERT（写 1 行）；已有设备在 60 秒内条件不成立，SQLite 不更新任何行，
// 不消耗写入额度，也不需要先 SELECT 再决定是否 UPDATE 的两次往返。

import { HttpError, json, readJsonBody, requireAuth } from './auth.js'

const MAX_DEVICE_ID_LENGTH = 256
const HEARTBEAT_WRITE_INTERVAL_MS = 60_000

// device_id 必填，1–256 字符（与地址簿口径一致：不 trim、不限制字符集）。
function parseDeviceId(value) {
  if (typeof value !== 'string') return ''
  if (value.length < 1 || value.length > MAX_DEVICE_ID_LENGTH) return ''
  return value
}

function optionalText(value, field, maxLength = 0) {
  if (value === undefined || value === null) return ''
  if (typeof value !== 'string') throw new HttpError(400, `invalid ${field}`)
  if (maxLength > 0 && value.length > maxLength) throw new HttpError(400, `invalid ${field}`)
  return value
}

function rowToItem(row) {
  return {
    device_id: row.device_id,
    name: row.name ?? '',
    platform: row.platform ?? '',
    last_seen: Number(row.last_seen ?? 0),
  }
}

// POST /api/devices
export async function heartbeatDevice(request, env) {
  const auth = await requireAuth(request, env.DB)
  if (!auth) throw new HttpError(401, 'unauthorized')

  const body = await readJsonBody(request)
  const deviceId = parseDeviceId(body.device_id)
  if (!deviceId) throw new HttpError(400, 'invalid device_id')
  const name = optionalText(body.name, 'name', 128)
  const platform = optionalText(body.platform, 'platform', 32)
  const now = Date.now()

  await env.DB
    .prepare(
      `INSERT INTO td_devices (username, device_id, name, platform, last_seen)
       VALUES (?, ?, ?, ?, ?)
       ON CONFLICT(username, device_id) DO UPDATE SET
         name = excluded.name,
         platform = excluded.platform,
         last_seen = excluded.last_seen
       WHERE excluded.last_seen - td_devices.last_seen > ?`,
    )
    .bind(auth.username, deviceId, name, platform, now, HEARTBEAT_WRITE_INTERVAL_MS)
    .run()
  return json({ ok: true })
}

// GET /api/devices
export async function listDevices(request, env) {
  const auth = await requireAuth(request, env.DB)
  if (!auth) throw new HttpError(401, 'unauthorized')

  const result = await env.DB
    .prepare(
      'SELECT device_id, name, platform, last_seen FROM td_devices WHERE username = ? ORDER BY last_seen DESC, device_id ASC',
    )
    .bind(auth.username)
    .all()
  const rows = (result?.results || []).map(rowToItem)
  // device_id 是 tailcat 地址（tc…），换中继/重登后地址会变，旧的地址行还留在表里。
  // 列表按「名称 + 平台」去重（保留 last_seen 最新的一条，SQL 已按 last_seen DESC 排）。
  // 没有名字的行不去重，避免把无名的陌生设备合并掉。
  const seen = new Set()
  const items = []
  for (const item of rows) {
    const name = String(item.name || '').trim().toLowerCase()
    if (name) {
      const key = `${name}\u0000${String(item.platform || '').toLowerCase()}`
      if (seen.has(key)) continue
      seen.add(key)
    }
    items.push(item)
  }
  return json({ items })
}
