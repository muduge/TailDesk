// TailDesk Cloud 入口：路由 + CORS + 统一错误处理。
//
// 只做账号 / 地址簿 / 设备列表这几件元数据的事；不建连接、不做信令、不做中继、
// 不写审计日志。所有处理函数返回 Response，错误统一 JSON {error}。
//
// CORS 策略：Origin 回显（不使用 *），允许 authorization / content-type 头；
// 任意路径的 OPTIONS 预检都直接 204。实际响应（包括错误响应）也带同样的头。

import {
  HttpError,
  error,
  json,
  login,
  logout,
  me,
  register,
  totpDisable,
  totpEnable,
  totpSetup,
} from './auth.js'
import { deleteAddressBook, listAddressBook, upsertAddressBook } from './addressbook.js'
import { heartbeatDevice, listDevices } from './devices.js'
import { PLATFORMS, latestForPlatform, listLatestReleases, normalizePlatform } from './releases.js'
import { claimShortId, resolveShortId } from './shortid.js'
import { handleOperator } from './operator.js'
import { ADMIN_HTML } from './operator-page.js'

const SERVICE = 'taildesk-cloud'
const VERSION = '0.1.0'
const CORS_ALLOW_HEADERS = 'authorization, content-type'
const CORS_ALLOW_METHODS = 'GET, POST, DELETE, OPTIONS'

function health() {
  return json({ ok: true, service: SERVICE, version: VERSION })
}

// 客户端自更新：从 R2 的安装包文件名里挑最新版本（规则与比较函数见 ./releases.js）。
// 不依赖 D1、不需要登录；发布新安装包到 R2 后这里自动给出新的版本号。
// 没有对应平台的安装包时返回 404 {error:'no release for platform'}，客户端按“暂无更新”处理。

async function updateLatest(request, env, url) {
  if (!env || !env.DOWNLOADS) return error(503, 'downloads not configured')
  const platform = normalizePlatform(url.searchParams.get('platform'))
  if (!platform) return error(400, 'unknown platform')
  // 默认只下发稳定版；客户端（当前版本号带 -beta 等后缀时）显式带 channel=beta 才包含预发布。
  // 这样 0.8.1 等老正式版用户不会被推送到 1.0.0-beta.1，未来 1.0.x-beta 也不会盖过正式版。
  const channel = (url.searchParams.get('channel') || '').toLowerCase()
  const includePrerelease = channel === 'beta' || channel === 'prerelease' ||
    url.searchParams.get('includePrerelease') === '1'
  const listing = await env.DOWNLOADS.list({ limit: 1000 })
  const best = latestForPlatform(listing.objects, platform, { includePrerelease })
  if (!best) return error(404, `no release for platform: ${platform}`)
  const res = json({
    platform,
    tag_name: `v${best.version}`,
    version: best.version,
    draft: false,
    // 版本号里带 -beta.1 之类的后缀就是预发布
    prerelease: best.version.includes('-'),
    url: `${url.origin}/download/${best.key}`,
    file: best.key,
    size: best.size,
  })
  res.headers.set('Cache-Control', 'public, max-age=300, must-revalidate')
  return res
}

// 所有平台的最新版本一览（官网 / 发布工具用）。
async function updatePlatforms(request, env, url) {
  if (!env || !env.DOWNLOADS) return error(503, 'downloads not configured')
  const out = await listLatestReleases(env, url.origin)
  const res = json({ platforms: out })
  res.headers.set('Cache-Control', 'public, max-age=300, must-revalidate')
  return res
}

// 管理后台页面壳：无需登录即可拿到 HTML（数据全部走需要 Cookie 的接口）。
// 只由 Worker 返回，不放进 public/ 静态目录，确保 /lg051222 与 /lg051222/ 都带安全响应头。
function operatorPage(request) {
  if (request.method !== 'GET' && request.method !== 'HEAD') {
    const response = error(405, 'method not allowed')
    response.headers.set('Allow', 'GET, HEAD')
    return response
  }
  const headers = {
    'Content-Type': 'text/html; charset=utf-8',
    'Cache-Control': 'no-store',
    'X-Robots-Tag': 'noindex, nofollow',
    'X-Content-Type-Options': 'nosniff',
    'X-Frame-Options': 'DENY',
    'Referrer-Policy': 'no-referrer',
    'Cross-Origin-Opener-Policy': 'same-origin',
    'Permissions-Policy': 'camera=(), microphone=(), geolocation=()',
    // 页面完全自包含（内联 CSS/JS/SVG，无外网请求），所以只允许同源连接与内联资源。
    'Content-Security-Policy':
      "default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; img-src 'self' data:; connect-src 'self'; base-uri 'none'; form-action 'self'; frame-ancestors 'none'",
  }
  return new Response(request.method === 'HEAD' ? null : ADMIN_HTML, { status: 200, headers })
}

// robots.txt：静态 public/robots.txt 存在时由静态资源层直接返回；这里做 Worker 兜底。
function robots() {
  const body = 'User-agent: *\nDisallow: /lg051222\nDisallow: /api/lg051222/\n'
  return new Response(body, {
    status: 200,
    headers: { 'Content-Type': 'text/plain; charset=utf-8', 'Cache-Control': 'public, max-age=3600' },
  })
}

// 路由表："METHOD /path" → 处理函数(request, env, url)。
const ROUTES = {
  'GET /api/health': health,
  'POST /api/register': register,
  'POST /api/login': login,
  'POST /api/logout': logout,
  'GET /api/me': me,
  'GET /api/totp/setup': totpSetup,
  'POST /api/totp/enable': totpEnable,
  'POST /api/totp/disable': totpDisable,
  'GET /api/addressbook': listAddressBook,
  'POST /api/addressbook': upsertAddressBook,
  'DELETE /api/addressbook': deleteAddressBook,
  'POST /api/devices': heartbeatDevice,
  'GET /api/devices': listDevices,
  'GET /api/update/latest': updateLatest,
  'GET /api/update/platforms': updatePlatforms,
  'POST /api/shortid/claim': claimShortId,
  'GET /api/shortid/resolve': resolveShortId,
  'GET /robots.txt': robots,
}

// 不依赖 D1 的路由；其余路由在 env.DB 缺失时直接 503。
const PUBLIC_ROUTES = new Set([
  'GET /api/health',
  'GET /api/update/latest',
  'GET /api/update/platforms',
  'GET /api/shortid/resolve',
  'GET /robots.txt',
])

// 路径 → 已注册的方法列表，用来区分 404（路径不存在）与 405（方法不对）。
const ALLOWED_METHODS = new Map()
for (const key of Object.keys(ROUTES)) {
  const [method, path] = key.split(' ')
  if (!ALLOWED_METHODS.has(path)) ALLOWED_METHODS.set(path, [])
  ALLOWED_METHODS.get(path).push(method)
}

function corsHeaders(origin) {
  const headers = {
    'Access-Control-Allow-Headers': CORS_ALLOW_HEADERS,
    'Access-Control-Allow-Methods': CORS_ALLOW_METHODS,
    Vary: 'Origin',
  }
  // 回显请求的 Origin；没有 Origin 头（curl / 桌面端直连）就不带这个头。
  if (origin) headers['Access-Control-Allow-Origin'] = origin
  return headers
}

function withCors(response, origin) {
  const headers = new Headers(response.headers)
  for (const [name, value] of Object.entries(corsHeaders(origin))) headers.set(name, value)
  return new Response(response.body, { status: response.status, headers })
}

function normalizePath(pathname) {
  if (pathname.length > 1 && pathname.endsWith('/')) {
    return pathname.replace(/\/+$/, '') || '/'
  }
  return pathname
}

async function dispatch(request, env, url) {
  const path = normalizePath(url.pathname)
  const method = request.method.toUpperCase()

  // 管理后台页面与 API（隐藏路径 /lg051222）。
  if (url.pathname === '/lg051222' || url.pathname === '/lg051222/') {
    return operatorPage(request)
  }
  if (path === '/api/lg051222' || path.startsWith('/api/lg051222/')) {
    if (!(env && env.DB)) return error(503, 'database not configured')
    return handleOperator(request, env, url)
  }

  const route = `${method} ${path}`
  const handler = ROUTES[route]

  if (!handler) {
    const allowed = ALLOWED_METHODS.get(path)
    if (allowed) {
      const response = error(405, 'method not allowed')
      response.headers.set('Allow', allowed.join(', '))
      return response
    }
    return error(404, 'not found')
  }

  if (!PUBLIC_ROUTES.has(route) && !(env && env.DB)) {
    return error(503, 'database not configured')
  }
  return handler(request, env, url)
}

// 官网下载：安装包放在 R2，Worker 直接流式返回（不占静态资源 25MiB 单文件上限）。
// 只允许安全文件名，避免路径穿越；只放 /download/<file> 一个桶，不暴露桶内其他对象。
const DOWNLOAD_RE = /^\/download\/([A-Za-z0-9][A-Za-z0-9._-]*)$/

async function download(request, env, url) {
  if (request.method !== 'GET' && request.method !== 'HEAD') {
    const response = error(405, 'method not allowed')
    response.headers.set('Allow', 'GET, HEAD')
    return response
  }
  const match = DOWNLOAD_RE.exec(url.pathname)
  if (!match) return error(404, 'not found')
  if (!env || !env.DOWNLOADS) return error(503, 'downloads not configured')
  const key = match[1]
  const object = await env.DOWNLOADS.get(key)
  if (!object) return error(404, 'not found')
  const headers = new Headers()
  object.writeHttpMetadata(headers)
  headers.set('Content-Type', headers.get('Content-Type') || 'application/octet-stream')
  headers.set('Content-Disposition', `attachment; filename="${key}"`)
  headers.set('Cache-Control', 'public, max-age=300, must-revalidate')
  headers.set('ETag', object.httpEtag)
  headers.set('Accept-Ranges', 'bytes')
  // 条件请求：ETag 没变就 304，避免客户端/代理重复下载 25MB。
  if (request.headers.get('If-None-Match') === object.httpEtag) {
    return new Response(null, { status: 304, headers })
  }
  // 断点续传 / 分段下载：Range: bytes=start-end（也支持 bytes=-suffix）。
  const range = request.headers.get('Range')
  if (range) {
    const m = /^bytes=(\d*)-(\d*)$/.exec(range.trim())
    if (m && (m[1] !== '' || m[2] !== '')) {
      let start
      let end
      if (m[1] === '') {
        const suffix = Math.min(Number(m[2]) || 0, object.size)
        start = object.size - suffix
        end = object.size - 1
      } else {
        start = Number(m[1])
        end = m[2] === '' ? object.size - 1 : Math.min(Number(m[2]), object.size - 1)
      }
      if (Number.isFinite(start) && Number.isFinite(end) && start >= 0 && start <= end && start < object.size) {
        const length = end - start + 1
        const part = await env.DOWNLOADS.get(key, { range: { offset: start, length } })
        if (!part) return error(404, 'not found')
        const partHeaders = new Headers(headers)
        partHeaders.set('Content-Length', String(length))
        partHeaders.set('Content-Range', `bytes ${start}-${end}/${object.size}`)
        partHeaders.set('ETag', part.httpEtag)
        if (request.method === 'HEAD') return new Response(null, { status: 206, headers: partHeaders })
        return new Response(part.body, { status: 206, headers: partHeaders })
      }
    }
  }
  headers.set('Content-Length', String(object.size))
  if (request.method === 'HEAD') return new Response(null, { status: 200, headers })
  return new Response(object.body, { status: 200, headers })
}

export default {
  async fetch(request, env, ctx) {
    const url = new URL(request.url)
    const origin = request.headers.get('Origin') || ''
    const isOperatorPath = url.pathname === '/lg051222' || url.pathname === '/lg051222/' || url.pathname.startsWith('/api/lg051222/')
    const isShortIdPath = url.pathname === '/api/shortid' || url.pathname.startsWith('/api/shortid/')
    // 管理后台与短 ID 接口不开放跨域（原生客户端直接用 HTTP，不需要 CORS；管理页同源）。
    const noCors = isOperatorPath || isShortIdPath || url.pathname === '/robots.txt'

    if (request.method === 'OPTIONS') {
      if (noCors) {
        return new Response(null, { status: 405, headers: { Allow: 'GET, POST, DELETE' } })
      }
      return new Response(null, { status: 204, headers: corsHeaders(origin) })
    }

    let response
    try {
      if (url.pathname === '/download' || url.pathname.startsWith('/download/')) {
        response = await download(request, env, url)
      } else {
        response = await dispatch(request, env, url)
      }
    } catch (err) {
      if (err instanceof HttpError) {
        response = error(err.status, err.message)
      } else {
        // D1 抖动 / 表没建等内部错误：日志留细节，响应只给笼统的 500。
        console.error('[taildesk-cloud] unhandled error:', (err && err.stack) || String(err))
        response = error(500, 'internal error')
      }
    }
    return noCors ? response : withCors(response, origin)
  },
}
