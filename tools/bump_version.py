# -*- coding: utf-8 -*-
"""一键升版本号：所有手改位置 + 官网 + worker public 同步。

用法：
    python tools/bump_version.py 0.8.1 [--build 2046]
        --build 不给时按 pubspec 现有 build 号 +1。

做的事（对照 tools/VERSION-BUMP-CHECKLIST.md）：
  1. app/Cargo.toml
  2. app/Cargo.lock（taildesk、rustdesk-portable-packer 两处）
  3. app/libs/portable/Cargo.toml
  4. app/src/version.rs 的 VERSION（BUILD_DATE 不要手改，构建时自动写）
  5. app/src/lib.rs 的 assert_eq!(super::VERSION, "x")
  6. app/flutter/pubspec.yaml 的 version: x.y.z+build
  7. tools/taildesk.iss 的 MyAppVersion
  8. site/index.html 的版本文案与下载文件名
  9. 把 site/index.html 复制到 cloud/cf-worker/public/index.html
不做的（构建后由 update_site_hashes.py 回填）：SHA-256 与文件大小。
"""
import argparse
import io
import os
import re
import shutil
import sys

APP = r'D:\taildesk\app'
TOOLS = r'D:\taildesk\tools'
SITE = r'D:\taildesk\site\index.html'
PUBLIC = r'D:\taildesk\cloud\cf-worker\public\index.html'


def rd(p):
    return io.open(p, encoding='utf-8').read()


def wr(p, s):
    io.open(p, 'w', encoding='utf-8', newline='\n').write(s)


def cur_version():
    s = rd(os.path.join(APP, 'Cargo.toml'))
    m = re.search(r'^version\s*=\s*"([0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z][0-9A-Za-z.-]*)?)"', s, re.M)
    if not m:
        sys.exit('ERROR: 读不到 Cargo.toml 的 version')
    return m.group(1)


def cur_build():
    s = rd(os.path.join(APP, 'flutter', 'pubspec.yaml'))
    m = re.search(r'^version:\s*[^\s]+\+(\d+)', s, re.M)
    return int(m.group(1)) if m else 0


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('new_version')
    ap.add_argument('--build', type=int, default=None)
    args = ap.parse_args()

    new = args.new_version.strip()
    if not re.fullmatch(r'[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z][0-9A-Za-z.-]*)?', new):
        sys.exit('ERROR: 版本号格式应为 x.y.z 或 x.y.z-beta.1')

    old = cur_version()
    if old == new:
        print(f'版本已经是 {new}，不重复改版本文本（仍会同步 public/index.html）。')
    build = args.build if args.build is not None else cur_build() + 1
    print(f'{old} -> {new}  (build {cur_build()} -> {build})')

    changed = []

    # 1. Cargo.toml
    p = os.path.join(APP, 'Cargo.toml')
    s = rd(p)
    s2 = re.sub(r'^(version\s*=\s*")[^\"]+(")', r'\g<1>' + new + r'\g<2>', s, count=1, flags=re.M)
    if s2 != s:
        wr(p, s2); changed.append('Cargo.toml')

    # 2. Cargo.lock
    p = os.path.join(APP, 'Cargo.lock')
    s = rd(p)
    for pkg in ('taildesk', 'rustdesk-portable-packer'):
        s = re.sub(r'(name = "' + pkg + r'"\nversion = ")[^"]+(")', r'\g<1>' + new + r'\g<2>', s)
    wr(p, s); changed.append('Cargo.lock')

    # 3. libs/portable/Cargo.toml
    p = os.path.join(APP, 'libs', 'portable', 'Cargo.toml')
    s = rd(p)
    s2 = re.sub(r'^(version\s*=\s*")[^\"]+(")', r'\g<1>' + new + r'\g<2>', s, count=1, flags=re.M)
    if s2 != s:
        wr(p, s2); changed.append('libs/portable/Cargo.toml')

    # 4. src/version.rs
    p = os.path.join(APP, 'src', 'version.rs')
    s = rd(p)
    s2 = re.sub(r'(pub const VERSION: &str = ")[^"]+(")', r'\g<1>' + new + r'\g<2>', s)
    if s2 != s:
        wr(p, s2); changed.append('src/version.rs')

    # 5. src/lib.rs assert
    p = os.path.join(APP, 'src', 'lib.rs')
    s = rd(p)
    s2 = re.sub(r'assert_eq!\(super::VERSION, "[^"]+"\);', f'assert_eq!(super::VERSION, "{new}");', s)
    if s2 != s:
        wr(p, s2); changed.append('src/lib.rs')

    # 6. pubspec.yaml
    p = os.path.join(APP, 'flutter', 'pubspec.yaml')
    s = rd(p)
    s2 = re.sub(r'^(version:\s*)[^\s]+', r'\g<1>' + f'{new}+{build}', s, count=1, flags=re.M)
    if s2 != s:
        wr(p, s2); changed.append('flutter/pubspec.yaml')

    # 7. iss
    p = os.path.join(TOOLS, 'taildesk.iss')
    s = rd(p)
    s2 = re.sub(r'(#define MyAppVersion ")[^"]+(")', r'\g<1>' + new + r'\g<2>', s)
    if s2 != s:
        wr(p, s2); changed.append('tools/taildesk.iss')

    # 8. site/index.html —— 只换「旧版本号」出现的位置，不动 Linux 的 0.5.10
    s = rd(SITE)
    before = s
    if old != new:
        s = s.replace(old, new)
    wr(SITE, s)
    changed.append(f'site/index.html ({before.count(old)} 处 {old} -> {new})')

    # 9. 同步 worker public
    shutil.copyfile(SITE, PUBLIC)
    changed.append('cloud/cf-worker/public/index.html (copied from site)')

    for c in changed:
        print('  ·', c)
    print('\n下一步：构建 Windows/Android → python tools/update_site_hashes.py → 上传 R2 → wrangler deploy')
    print('注意：便携版 Host-Native.exe 与 Linux deb 不会自动跟着升，需单独处理。')


if __name__ == '__main__':
    main()
