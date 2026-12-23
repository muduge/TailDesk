// 生成 32 字节（hex 64 字符）验证码密钥并写入本机凭据目录。
// 用法：node scripts/gen-captcha-secret.mjs [输出路径]
// 只打印路径与长度，绝不打印密钥本身；密钥只通过 `wrangler secret put` 的 stdin 传给 Cloudflare。
import { randomBytes } from 'node:crypto'
import { mkdirSync, writeFileSync } from 'node:fs'
import { dirname } from 'node:path'

const target = process.argv[2] || 'D:/taildesk/secrets/captcha-secret.txt'
mkdirSync(dirname(target), { recursive: true })
const secret = randomBytes(32).toString('hex')
writeFileSync(target, secret, { encoding: 'utf8' })
console.log('written:', target, 'chars:', secret.length)
