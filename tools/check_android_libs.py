# -*- coding: utf-8 -*-
r"""校验 jniLibs 里的 Android 原生库是不是当前源码版本编出来的。

背景：tools/stage_android_libs.py 曾经写死从 dist\TailDesk-0.5.10-android-arm64.apk
抽 .so 塞进 jniLibs，导致 0.7.0~0.8.0 所有 Android 包的 Rust/Go 内核其实还是 0.5.10。
现在改为：原生库必须由 flutter/ndk_arm64.sh 从当前源码编译，本脚本只做校验，
不通过就退出码非 0，构建脚本据此中止。

用法：
    python tools/check_android_libs.py [--version 0.8.1]
不传 --version 时从 app/flutter/pubspec.yaml 读取。
"""
import argparse
import hashlib
import os
import re
import sys

# Windows 控制台默认 GBK，打印 ✓ / 中文可能抛 UnicodeEncodeError
try:
    sys.stdout.reconfigure(encoding='utf-8', errors='replace')
    sys.stderr.reconfigure(encoding='utf-8', errors='replace')
except Exception:
    pass

APP = r'D:\taildesk\app'
JNI = os.path.join(APP, 'flutter', 'android', 'app', 'src', 'main', 'jniLibs', 'arm64-v8a')
NEED = ('libtaildesk.so', 'libtailcat.so', 'libc++_shared.so')
# libtaildesk.so 里能搜到的版本串形如 0.8.1 / 0.5.10
VER_RE = re.compile(rb'\b(\d+\.\d+\.\d+)\b')


def read_pubspec_version():
    p = os.path.join(APP, 'flutter', 'pubspec.yaml')
    with open(p, encoding='utf-8') as f:
        for line in f:
            if line.startswith('version:'):
                raw = line.split(':', 1)[1].strip()
                return raw.split('+')[0]
    raise SystemExit('ERROR: 无法从 pubspec.yaml 读到 version')


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--version', default=None)
    args = ap.parse_args()
    want = args.version or read_pubspec_version()

    problems = []
    print(f'期望版本: {want}')
    print(f'jniLibs 目录: {JNI}')

    if not os.path.isdir(JNI):
        print('ERROR: jniLibs 目录不存在。请先跑 flutter/ndk_arm64.sh 编译原生库。', file=sys.stderr)
        return 2

    for name in NEED:
        path = os.path.join(JNI, name)
        if not os.path.exists(path):
            problems.append(f'{name} 缺失')
            continue
        size = os.path.getsize(path)
        digest = hashlib.sha256(open(path, 'rb').read()).hexdigest()[:16]
        print(f'  {name:20} {size:>12,} B  sha256:{digest}…')

    # 最关键：libtaildesk.so 内必须出现当前版本串
    td = os.path.join(JNI, 'libtaildesk.so')
    if os.path.exists(td):
        data = open(td, 'rb').read()
        # 注意：不能用 \b 词边界——版本串在二进制里紧挨着别的词
        # （"...releases/latest0.8.0User-Agent..."），\b 匹配不到。
        if want.encode() not in data:
            found = {m.group(1).decode() for m in VER_RE.finditer(data)}
            nearby = sorted(v for v in found if v.startswith(want.rsplit('.', 1)[0] + '.'))
            problems.append(
                f'libtaildesk.so 内找不到版本串 {want}'
                + (f'（附近只有 {nearby}）' if nearby else '')
                + ' → 原生库不是当前源码编的')
        else:
            print(f'  libtaildesk.so 内已找到版本串 {want} ✓')

    if problems:
        print('\n校验失败：', file=sys.stderr)
        for p in problems:
            print('  - ' + p, file=sys.stderr)
        print('\n修复：cd app && ANDROID_NDK_HOME=<ndk> bash flutter/ndk_arm64.sh', file=sys.stderr)
        return 1

    print('\n校验通过：原生库与当前版本一致。')
    return 0


if __name__ == '__main__':
    sys.exit(main())
