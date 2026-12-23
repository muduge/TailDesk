// 极简内存限流（固定窗口）：每个 isolate 独立计数，重启即清零。
// 用于公开短 ID 查询、管理员登录/IP 级限流等“基本限流”；不追求跨节点精确。
// 短 ID claim 的“每账号每小时 60 次”走 D1 审计表精确计数，见 shortid.js。

const buckets = new Map()

export function clientIp(request) {
  const cf = request.headers.get('CF-Connecting-IP')
  if (cf) return cf.trim().slice(0, 64)
  const xff = request.headers.get('X-Forwarded-For')
  if (xff) return xff.split(',')[0].trim().slice(0, 64)
  return 'unknown'
}

export function rateLimit(key, limit, windowMs) {
  const now = Date.now()
  let bucket = buckets.get(key)
  if (!bucket || now >= bucket.resetAt) {
    bucket = { count: 0, resetAt: now + windowMs }
    buckets.set(key, bucket)
  }
  bucket.count += 1
  // 偶尔清理过期桶，避免长期运行的 isolate 内存增长。
  if (buckets.size > 5000) {
    for (const [k, v] of buckets) {
      if (now >= v.resetAt) buckets.delete(k)
    }
  }
  const ok = bucket.count <= limit
  return {
    ok,
    limit,
    remaining: Math.max(0, limit - bucket.count),
    retryAfter: Math.max(1, Math.ceil((bucket.resetAt - now) / 1000)),
  }
}
