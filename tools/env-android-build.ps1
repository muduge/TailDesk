# Android arm64 原生库本地构建环境（Windows 主机）。
# 用法： . D:\taildesk\tools\env-android-build.ps1  然后 cd D:\taildesk\app; cargo ... build --target aarch64-linux-android --release --features flutter
# 说明：在 Windows 主机交叉编译 Android 遇到的几个坑都在这里兜住：
#   1. 默认工具链是 windows-gnu -> 必须用 MSVC，否则 dlltool / link 出错
#   2. MSVC link.exe 必须排在 Git 的 /usr/bin/link.exe 之前
#   3. openSSL 需要 perl（Git 自带 perl 缺 Locale::Maketext::Simple，用 vcpkg msys2 的）+ make（shims\make.cmd -> mingw32-make）
#   4. OpenSSL Makefile 里 CC 含反斜杠会被 msys sh 吃掉 -> CC/CXX/AR/RANLIB 用正斜杠 NDK clang
#   5. libsodium-sys 在 msvc 主机上按主机分支找库 -> SODIUM_LIB_DIR 指向 tools\android-libs（同时放 liblibsodium.a 与 libsodium.lib）
#   6. bindgen 需要 clang 资源目录（stddef.h）-> -resource-dir 指向 tools\clang-resource
. D:\taildesk\tools\msvc-env.ps1 | Out-Null

$ndk = 'C:/Android/Sdk/ndk/28.2.13676358'
$bin = "$ndk/toolchains/llvm/prebuilt/windows-x86_64/bin"
$sysroot = "$ndk/toolchains/llvm/prebuilt/windows-x86_64/sysroot"

$env:ANDROID_NDK_HOME = $ndk
$env:ANDROID_NDK_ROOT = $ndk
$env:ANDROID_NDK_HOST_TAG = 'windows-x86_64'
$env:VCPKG_ROOT = 'C:\vcpkg'
$env:RUSTUP_TOOLCHAIN = 'stable-x86_64-pc-windows-msvc'
$env:TAILCAT_CC = "$bin/aarch64-linux-android21-clang.cmd"
$env:CC_aarch64_linux_android = "$bin/clang.exe"
$env:CXX_aarch64_linux_android = "$bin/clang++.exe"
$env:AR_aarch64_linux_android = "$bin/llvm-ar.exe"
$env:RANLIB_aarch64_linux_android = "$bin/llvm-ranlib.exe"
$env:CFLAGS_aarch64_linux_android = "--target=aarch64-linux-android21 --sysroot=$sysroot"
$env:CXXFLAGS_aarch64_linux_android = "--target=aarch64-linux-android21 --sysroot=$sysroot"
$env:CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER = "$bin/aarch64-linux-android21-clang.cmd"
$env:BINDGEN_EXTRA_CLANG_ARGS = "--target=aarch64-linux-android21 --sysroot=$sysroot -resource-dir=D:/taildesk/tools/clang-resource"
$env:LIBCLANG_PATH = 'C:\Program Files\LLVM\bin'
$env:SODIUM_LIB_DIR = 'D:/taildesk/tools/android-libs'
$env:HTTPS_PROXY = 'http://127.0.0.1:7897'
$env:HTTP_PROXY = 'http://127.0.0.1:7897'

$msysperl = 'C:\vcpkg\downloads\tools\msys2\5d8d975f85631a0e\usr\bin'
$base = ($env:PATH -split ';' | Where-Object { $_ -and $_ -notmatch 'mingw64|Git\\usr\\bin|Git\\bin|msys2' } | Select-Object -Unique) -join ';'
$env:PATH = "C:\Users\Lenovo\.cargo\bin;$base;D:\taildesk\tools\shims;$msysperl"
Write-Host 'Android build env ready (NDK 28.2 / vcpkg C:\vcpkg / toolchain MSVC)' -ForegroundColor Cyan
