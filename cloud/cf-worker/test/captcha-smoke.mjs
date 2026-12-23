// 图片验证码单元冒烟测试（纯本地，不联网、不碰 D1）。
// 运行：node test/captcha-smoke.mjs
// 覆盖：PNG 结构/尺寸、字符集、令牌加解密、过期、篡改、一次性、大小写不敏感。

import { mkdirSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { CAPTCHA_ALPHABET, CAPTCHA_TTL_MS, generateCaptcha, verifyCaptcha } from '../src/captcha.js'

const here = dirname(fileURLToPath(import.meta.url))
const outDir = join(here, '..', '.captcha-out')
const env = { CAPTCHA_SECRET: 'local-test-captcha-secret-0123456789abcdef' }

let failures = 0
function check(name, cond, extra) {
  if (cond) {
    console.log('  ok   ' + name)
  } else {
    failures += 1
    console.log('  FAIL ' + name + (extra === undefined ? '' : ' → ' + extra))
  }
}

function readU32(bytes, offset) {
  return ((bytes[offset] << 24) | (bytes[offset + 1] << 16) | (bytes[offset + 2] << 8) | bytes[offset + 3]) >>> 0
}

function listChunks(png) {
  const types = []
  let offset = 8
  while (offset + 8 <= png.length) {
    const length = readU32(png, offset)
    types.push(String.fromCharCode(...png.subarray(offset + 4, offset + 8)))
    offset += 12 + length
  }
  return types
}

async function main() {
  mkdirSync(outDir, { recursive: true })
  const captcha = await generateCaptcha(env)

  console.log('PNG / 字符集')
  const png = captcha.png
  check('PNG magic bytes', [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a].every((b, i) => png[i] === b))
  check('chunk 顺序 IHDR/IDAT/IEND', listChunks(png).join(',') === 'IHDR,IDAT,IEND', listChunks(png).join(','))
  check('宽度 160', readU32(png, 16) === 160, readU32(png, 16))
  check('高度 56', readU32(png, 20) === 56, readU32(png, 20))
  check('位深 8 / RGBA(6)', png[24] === 8 && png[25] === 6, png[24] + '/' + png[25])
  check('体积合理（< 80KB）', png.length > 500 && png.length < 80_000, png.length + ' bytes')
  check('验证码 5 位', captcha.code.length === 5, captcha.code.length)
  check(
    '字符集不含 0/O/1/I/l',
    [...captcha.code].every((ch) => CAPTCHA_ALPHABET.includes(ch)),
    captcha.code,
  )

  // 落盘 3 张，方便人工/看图工具确认字符确实画出来了。
  const samples = [captcha]
  for (let i = 0; i < 2; i++) samples.push(await generateCaptcha(env))
  samples.forEach((item, index) => {
    writeFileSync(join(outDir, `captcha-${index + 1}.png`), item.png)
    console.log(`  sample ${index + 1}: code=${item.code} size=${item.png.length}`)
  })

  console.log('令牌校验')
  const okResult = await verifyCaptcha(env, captcha.code, captcha.token)
  check('正确验证码 → ok', okResult.ok === true, JSON.stringify(okResult))
  const reuse = await verifyCaptcha(env, captcha.code, captcha.token)
  check('同一令牌二次使用 → reused', reuse.reason === 'reused', reuse.reason)

  const lower = await generateCaptcha(env)
  const lowerResult = await verifyCaptcha(env, lower.code.toLowerCase(), lower.token)
  check('大小写不敏感', lowerResult.ok === true, JSON.stringify(lowerResult))

  const wrong = await generateCaptcha(env)
  const wrongCode = wrong.code[0] === 'A' ? 'B' + wrong.code.slice(1) : 'A' + wrong.code.slice(1)
  const wrongResult = await verifyCaptcha(env, wrongCode, wrong.token)
  check('错误答案 → mismatch', wrongResult.reason === 'mismatch', wrongResult.reason)

  const expired = await generateCaptcha(env, Date.now() - CAPTCHA_TTL_MS - 1000)
  const expiredResult = await verifyCaptcha(env, expired.code, expired.token)
  check('过期令牌 → expired', expiredResult.reason === 'expired', expiredResult.reason)

  const tampered = await generateCaptcha(env)
  const flip = tampered.token.slice(0, -3) + (tampered.token.slice(-3, -2) === 'A' ? 'B' : 'A') + tampered.token.slice(-2)
  const tamperResult = await verifyCaptcha(env, tampered.code, flip)
  check('篡改令牌 → malformed', tamperResult.reason === 'malformed', tamperResult.reason)

  const noToken = await verifyCaptcha(env, 'ABCDE', '')
  check('缺令牌 → missing', noToken.reason === 'missing', noToken.reason)

  const noSecret = await verifyCaptcha({}, 'ABCDE', captcha.token)
  check('未配置密钥 → misconfigured', noSecret.reason === 'misconfigured', noSecret.reason)

  console.log(failures === 0 ? '\nALL PASS' : `\n${failures} FAILED`)
  process.exitCode = failures === 0 ? 0 : 1
}

main()
