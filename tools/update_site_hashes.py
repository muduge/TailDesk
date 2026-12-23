# -*- coding: utf-8 -*-
"""构建完安装包后，把官网上的 SHA-256 与文件大小回填成 dist 里实际产物的值，
并同步到 cloud/cf-worker/public/index.html。

用法：
    python tools/update_site_hashes.py [--version 0.8.1]
不传 --version 时读 app/Cargo.toml。

只回填 Windows 安装包 与 Android APK 两张卡片；
Linux（仍是 0.5.10 旧包）与便携 Host-Native.exe 不自动改，需要单独处理。
"""
import argparse
import hashlib
import io
import os
import re
import shutil
import sys

APP = r'D:\taildesk\app'
DIST = r'D:\taildesk\dist'
SITE = r'D:\taildesk\site\index.html'
PUBLIC = r'D:\taildesk\cloud\cf-worker\public\index.html'


def cur_version():
    s = io.open(os.path.join(APP, 'Cargo.toml'), encoding='utf-8').read()
    return re.search(r'^version\s*=\s*"([0-9]+\.[0-9]+\.[0-9]+)"', s, re.M).group(1)


def mb(n):
    return f'{n / 1048576:.1f} MB'


def info(path):
    data = open(path, 'rb').read()
    return len(data), hashlib.sha256(data).hexdigest()


def patch_card(s, aria_label, new_size_text, new_sha, new_size_hint=None):
    """在一个 <aside aria-label="..."> 块内替换 data-copy / hash-code / 大小文案。"""
    start = s.find(f'aria-label="{aria_label}"')
    if start < 0:
        raise SystemExit(f'ERROR: 找不到卡片 aria-label="{aria_label}"')
    end = s.find('</aside>', start)
    block = s[start:end]

    # 1) SHA-256（data-copy 和 hash-code 两处，都换成新值）
    block2, n_sha = re.subn(r'[0-9a-f]{64}', new_sha, block)
    if n_sha == 0:
        raise SystemExit(f'ERROR: {aria_label} 卡片里找不到 64 位 SHA')

    # 2) 大小：形如「25.5 MB」/「31.8 MB」
    block3, n_mb = re.subn(r'\d+(?:\.\d+)? MB', new_size_text, block2)
    if n_mb == 0:
        raise SystemExit(f'ERROR: {aria_label} 卡片里找不到 xx.x MB 的大小文案')

    return s[:start] + block3 + s[end:], n_sha, n_mb


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--version', default=None)
    args = ap.parse_args()
    ver = args.version or cur_version()

    win = os.path.join(DIST, f'TailDesk-{ver}-setup.exe')
    apk = os.path.join(DIST, f'TailDesk-{ver}-android-arm64.apk')
    for p in (win, apk):
        if not os.path.exists(p):
            sys.exit(f'ERROR: 产物不存在: {p}')

    w_size, w_sha = info(win)
    a_size, a_sha = info(apk)
    print(f'Windows  {w_size:,} B  {mb(w_size)}  {w_sha}')
    print(f'Android  {a_size:,} B  {mb(a_size)}  {a_sha}')

    s = io.open(SITE, encoding='utf-8').read()
    s, n1, m1 = patch_card(s, '安装包校验信息', mb(w_size), w_sha)
    s, n2, m2 = patch_card(s, 'Android 安装包', mb(a_size), a_sha)
    io.open(SITE, 'w', encoding='utf-8', newline='\n').write(s)
    shutil.copyfile(SITE, PUBLIC)
    print(f'已回填：Windows 卡片 sha×{n1} 大小×{m1}；Android 卡片 sha×{n2} 大小×{m2}')
    print('已同步 site/index.html → cloud/cf-worker/public/index.html')
    print('下一步：wrangler r2 object put … --remote → wrangler deploy')


if __name__ == '__main__':
    main()
