// 把自包含管理页 HTML 内联成 Worker 可直接 import 的 JS 模块（JSON 字符串，避免模板字面量转义问题）。
// 用法：node scripts/build-page.mjs
import { readFileSync, writeFileSync } from 'node:fs'
import { fileURLToPath } from 'node:url'
import { dirname, join } from 'node:path'

const here = dirname(fileURLToPath(import.meta.url))
const htmlPath = join(here, '..', 'src', 'operator-page.html')
const outPath = join(here, '..', 'src', 'operator-page.js')
const html = readFileSync(htmlPath, 'utf8')
const out =
  '// AUTO-GENERATED from src/operator-page.html by scripts/build-page.mjs — do not edit by hand.\n' +
  '// TailDesk 管理后台页面（隐藏路径 /lg051222）。全部内联 CSS/JS/SVG，不依赖任何外网资源。\n' +
  'export const ADMIN_HTML = ' +
  JSON.stringify(html) +
  '\n'
writeFileSync(outPath, out, 'utf8')
console.log('generated operator-page.js:', out.length, 'chars; html:', html.length, 'chars')
