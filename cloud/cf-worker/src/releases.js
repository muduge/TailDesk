// 安装包版本识别（R2 对象名 → 各平台最新版本）。
// 与 /api/update/latest、/api/update/platforms 以及管理后台 /releases 共用。
//
// 命名约定（R2 对象名），版本号可以是 `x.y.z`，也可以带预发布后缀 `x.y.z-beta.1`：
//   Windows  TailDesk-<ver>-setup.exe
//   Android  TailDesk-<ver>-android.apk / TailDesk-<ver>-android-arm64.apk
//   Linux    TailDesk-<ver>-linux-x86_64.deb / TailDesk-<ver>-linux-x64.deb / .AppImage / .tar.gz
//   macOS    TailDesk-<ver>-macos-universal.dmg / -macos-arm64.dmg / -macos-x64.dmg
//
// 版本比较按语义化版本：1.0.0-beta.1 < 1.0.0-beta.2 < 1.0.0 < 1.0.1。

const VER = String.raw`(\d+)\.(\d+)\.(\d+)(?:-([0-9A-Za-z][0-9A-Za-z.-]*))?`

export const PLATFORM_PATTERNS = {
  windows: new RegExp(`^TailDesk-${VER}-setup\\.exe$`),
  android: new RegExp(`^TailDesk-${VER}-android(?:-[A-Za-z0-9_]+)?\\.apk$`),
  linux: new RegExp(`^TailDesk-${VER}-linux(?:-[A-Za-z0-9_.]+)?\\.(AppImage|deb|tar\\.gz|rpm)$`),
  macos: new RegExp(`^TailDesk-${VER}-macos(?:-[A-Za-z0-9_]+)?\\.(dmg|pkg|zip)$`),
}
export const PLATFORMS = Object.keys(PLATFORM_PATTERNS)
export const DEFAULT_PLATFORM = 'windows'

// 从文件名正则的 match 结果里拼出版本字符串（数字段 + 可选预发布后缀）。
export function versionFromMatch(m) {
  return `${m[1]}.${m[2]}.${m[3]}` + (m[4] ? `-${m[4]}` : '')
}

// 把版本字符串解析成可比较的结构；解析不了返回 null。
export function parseVersion(raw) {
  const m = /^[vV]?(\d+)\.(\d+)\.(\d+)(?:-([0-9A-Za-z][0-9A-Za-z.-]*))?(?:\+.*)?$/.exec(
    String(raw == null ? '' : raw).trim(),
  )
  if (!m) return null
  return {
    core: [Number(m[1]), Number(m[2]), Number(m[3])],
    pre: m[4] ? m[4].split('.').map((s) => (/^\d+$/.test(s) ? Number(s) : s)) : [],
  }
}

// 数字段比较（保留旧导出名，避免其它调用方坏掉）。
export function compareVersionTuple(a, b) {
  for (let i = 0; i < 3; i++) {
    const d = Number(a[i] || 0) - Number(b[i] || 0)
    if (d !== 0) return d
  }
  return 0
}

// 语义化版本比较（含预发布）：a > b 返回正数，a < b 返回负数，相等返回 0。
// 规则：核心数字段大者大；同核心时，有预发布后缀的 < 没有的（1.0.0-beta < 1.0.0）；
// 两边都有后缀时按段比较：数字段数值比较，字符串段字典序比较，数字段 < 字符串段。
export function compareVersions(a, b) {
  const pa = typeof a === 'string' ? parseVersion(a) : a
  const pb = typeof b === 'string' ? parseVersion(b) : b
  if (!pa && !pb) return 0
  if (!pa) return -1
  if (!pb) return 1
  const d = compareVersionTuple(pa.core, pb.core)
  if (d !== 0) return d
  const A = pa.pre
  const B = pb.pre
  if (A.length === 0 && B.length === 0) return 0
  if (A.length === 0) return 1 // 正式版 > 预发布
  if (B.length === 0) return -1
  const n = Math.min(A.length, B.length)
  for (let i = 0; i < n; i++) {
    const x = A[i]
    const y = B[i]
    if (x === y) continue
    const xn = typeof x === 'number'
    const yn = typeof y === 'number'
    if (xn && yn) return x - y
    if (xn && !yn) return -1
    if (!xn && yn) return 1
    return x < y ? -1 : 1
  }
  return A.length - B.length
}

export function normalizePlatform(raw) {
  const p = String(raw || '').trim().toLowerCase()
  if (!p || p === 'win' || p === 'win32' || p === 'windows') return DEFAULT_PLATFORM
  if (p === 'darwin' || p === 'osx' || p === 'mac' || p === 'macos') return 'macos'
  if (p === 'linux' || p === 'linux-x64' || p === 'gnu' || p === 'musl') return 'linux'
  if (p === 'android' || p === 'apk') return 'android'
  return null
}

// includePrerelease=false（默认）时只返回稳定版；只有显式要求 beta 的调用方才包含预发布。
export function latestForPlatform(objects, platform, opts) {
  const re = PLATFORM_PATTERNS[platform]
  if (!re) return null
  const includePrerelease = !!(opts && opts.includePrerelease)
  let best = null
  for (const obj of objects || []) {
    const m = re.exec(obj.key)
    if (!m) continue
    const version = versionFromMatch(m)
    if (!includePrerelease && version.includes('-')) continue
    if (!best || compareVersions(version, best.version) > 0) {
      best = {
        version,
        key: obj.key,
        size: obj.size,
      }
    }
  }
  return best
}

// 返回 { windows: {version,url,file,size}|null, android: ..., linux: ..., macos: ... }。
// 未配置 R2 绑定返回 null。
export async function listLatestReleases(env, origin) {
  if (!env || !env.DOWNLOADS) return null
  const listing = await env.DOWNLOADS.list({ limit: 1000 })
  const out = {}
  for (const p of PLATFORMS) {
    // 平台总览（后台 / 官网）始终给出最新版本，包括预发布；下发通道的过滤只在
    // /api/update/latest 里做（默认稳定版，channel=beta 才包含预发布）。
    const best = latestForPlatform(listing.objects, p, { includePrerelease: true })
    out[p] = best
      ? {
          version: best.version,
          url: `${origin}/download/${best.key}`,
          file: best.key,
          size: best.size,
        }
      : null
  }
  return out
}
