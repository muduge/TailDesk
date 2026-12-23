// 冒烟测试共用的图片验证码工具：测试侧用同一个 CAPTCHA_SECRET 解开令牌拿答案
// （生产前端只能拿到密文，这正是加密令牌的意义）。不参与线上代码。

export const TEST_CAPTCHA_SECRET = 'local-test-captcha-secret-0123456789abcdef'

function b64urlToBytes(text) {
  const normalized = String(text).replace(/-/g, '+').replace(/_/g, '/')
  return Buffer.from(normalized + '='.repeat((4 - (normalized.length % 4)) % 4), 'base64')
}

async function captchaKey(secret) {
  const digest = await globalThis.crypto.subtle.digest(
    'SHA-256',
    new TextEncoder().encode('taildesk-captcha-v1|' + secret),
  )
  return globalThis.crypto.subtle.importKey('raw', digest, { name: 'AES-GCM' }, false, ['encrypt', 'decrypt'])
}

// opCall(method, path, cookie, body) 由各测试文件传入。
export function createCaptchaHelpers(opCall, secret = TEST_CAPTCHA_SECRET) {
  async function decrypt(token) {
    const raw = b64urlToBytes(token)
    const key = await captchaKey(secret)
    const plain = await globalThis.crypto.subtle.decrypt(
      { name: 'AES-GCM', iv: raw.subarray(0, 12) },
      key,
      raw.subarray(12),
    )
    return new TextDecoder().decode(plain).split('|')[0]
  }

  // 手工签一张指定过期时间的令牌（用于过期 / 篡改用例）。
  async function makeToken(code, exp) {
    const key = await captchaKey(secret)
    const iv = globalThis.crypto.getRandomValues(new Uint8Array(12))
    const cipher = new Uint8Array(
      await globalThis.crypto.subtle.encrypt(
        { name: 'AES-GCM', iv },
        key,
        new TextEncoder().encode(`${code}|${exp}|test`),
      ),
    )
    return Buffer.concat([Buffer.from(iv), Buffer.from(cipher)])
      .toString('base64')
      .replace(/\+/g, '-')
      .replace(/\//g, '_')
      .replace(/=+$/, '')
  }

  // 每次登录尝试都要一张新验证码（令牌一次性）。
  async function pair() {
    const res = await opCall('GET', '/api/lg051222/captcha', '')
    if (res.status !== 200 || !res.json || !res.json.token) {
      throw new Error('captcha endpoint failed: ' + res.status)
    }
    return { captcha: await decrypt(res.json.token), captcha_token: res.json.token, res }
  }

  async function withCaptcha(extra) {
    return { ...(extra || {}), ...(await pair()) }
  }

  return { decrypt, makeToken, pair, withCaptcha }
}
