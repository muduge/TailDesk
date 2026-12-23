// 地址簿：每个账号自己的设备地址列表（只存元数据，不含任何连接信息）。
//
//   GET    /api/addressbook               → { items:[{device_id, name, server, perms, updated_at}] }
//   POST   /api/addressbook               → { ok:true }（username + device_id 整条覆盖，updated_at = now）
//   DELETE /api/addressbook?device_id=xxx → { ok:true }（不存在也回 ok，幂等）
//
// 列表按 updated_at 倒序；同一毫秒时用 device_id 升序保证顺序稳定。
// POST 的可选字段为合并语义：没传的字段保留原值（新条目按空串 / 0 落库）。

import { HttpError, json, readJsonBody, requireAuth } from './auth.js'

const MAX_DEVICE_ID_LENGTH = 256

// device_id 必填，1–256 字符（不 trim、不做字符集限制）。
function parseDeviceId(value) {
  if (typeof value !== 'string') return ''
  if (value.length < 1 || value.length > MAX_DEVICE_ID_LENGTH) return ''
  return value
}

// 可选文本字段：缺省 / null → ''；给了就必须是字符串，并限制长度防止把 16KB 塞进行里。
function optionalText(value, field, maxLength = 0) {
  if (value === undefined || value === null) return ''
  if (typeof value !== 'string') throw new HttpError(400, `invalid ${field}`)
  if (maxLength > 0 && value.length > maxLength) throw new HttpError(400, `invalid ${field}`)
  return value
}

// 可选 perms：缺省 / null → 0；必须是有限数字，小数截断为整数。
function parsePerms(value) {
  if (value === undefined || value === null) return 0
  if (typeof value !== 'number' || !Number.isFinite(value) || value < 0 || value > 0xffffffff) {
    throw new HttpError(400, 'invalid perms')
  }
  return Math.trunc(value)
}

function rowToItem(row) {
  return {
    device_id: row.device_id,
    name: row.name ?? '',
    server: row.server ?? '',
    perms: Number(row.perms ?? 0),
    updated_at: Number(row.updated_at ?? 0),
  }
}

// GET /api/addressbook
export async function listAddressBook(request, env) {
  const auth = await requireAuth(request, env.DB)
  if (!auth) throw new HttpError(401, 'unauthorized')

  const result = await env.DB
    .prepare(
      'SELECT device_id, name, server, perms, updated_at FROM td_addressbook WHERE username = ? ORDER BY updated_at DESC, device_id ASC',
    )
    .bind(auth.username)
    .all()
  const items = (result?.results || []).map(rowToItem)
  return json({ items })
}

// POST /api/addressbook
export async function upsertAddressBook(request, env) {
  const auth = await requireAuth(request, env.DB)
  if (!auth) throw new HttpError(401, 'unauthorized')

  const body = await readJsonBody(request)
  const deviceId = parseDeviceId(body.device_id)
  if (!deviceId) throw new HttpError(400, 'invalid device_id')

  // 可选字段采用「传了就更新，没传就保留原值」的合并语义：
  // 客户端在新增时可能只填 device_id + name，不能把已存的 server 冲掉。
  const has = (v) => v !== undefined && v !== null
  const existing = await env.DB
    .prepare('SELECT name, server, perms FROM td_addressbook WHERE username = ? AND device_id = ?')
    .bind(auth.username, deviceId)
    .first()
  const name = has(body.name) ? optionalText(body.name, 'name', 128) : (existing?.name ?? '')
  const server = has(body.server) ? optionalText(body.server, 'server', 256) : (existing?.server ?? '')
  const perms = has(body.perms) ? parsePerms(body.perms) : Number(existing?.perms ?? 0)
  const now = Date.now()

  await env.DB
    .prepare(
      `INSERT INTO td_addressbook (username, device_id, name, server, perms, updated_at)
       VALUES (?, ?, ?, ?, ?, ?)
       ON CONFLICT(username, device_id) DO UPDATE SET
         name = excluded.name,
         server = excluded.server,
         perms = excluded.perms,
         updated_at = excluded.updated_at`,
    )
    .bind(auth.username, deviceId, name, server, perms, now)
    .run()
  return json({ ok: true })
}

// DELETE /api/addressbook?device_id=xxx
export async function deleteAddressBook(request, env, url) {
  const auth = await requireAuth(request, env.DB)
  if (!auth) throw new HttpError(401, 'unauthorized')

  const deviceId = parseDeviceId(url.searchParams.get('device_id') ?? '')
  if (!deviceId) throw new HttpError(400, 'invalid device_id')

  await env.DB
    .prepare('DELETE FROM td_addressbook WHERE username = ? AND device_id = ?')
    .bind(auth.username, deviceId)
    .run()
  return json({ ok: true })
}
