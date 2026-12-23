# 构建 TailDesk

除非特别说明，命令都在仓库根目录执行。首次构建需要联网拉依赖。

## 工具链

- **Rust**：stable（`rustup target add aarch64-linux-android` 供 Android 用）。
- **Flutter**：**3.24.5**（本仓库的 flutter_rust_bridge 生成物与这个 SDK 对齐，换大版本可能编译不过）。
- **Go**：版本见 [libs/tailcat-ffi/go.mod](libs/tailcat-ffi/go.mod)（当前 1.27.x）。
- **vcpkg**：编解码依赖（aom / libvpx / libyuv / opus / ffmpeg 等），见 [vcpkg.json](vcpkg.json)。Windows 上装 `x64-windows-static` 三元组，Android 装 `arm64-android`。⚠️ vcpkg manifest 模式一次只能装一个三元组：切平台前要先把另一套装回来（有缓存时很快）。
- **Windows**：Visual Studio Build Tools（MSVC）、Windows SDK、Inno Setup 6（`ISCC.exe`）。
- **Android**：Android SDK（compileSdk 36）、NDK 28.2、Java 17、Git Bash。
- **Linux**：GTK3、X11/XCB、音频、GStreamer 等，按 `build.py` 的要求安装。

本仓库不依赖 git submodule；`libs/hbb_common` 是 vendored 的。

## 生成的 bridge 文件

Flutter ↔ Rust 的 flutter_rust_bridge 生成物（`src/bridge_generated.rs`、`src/bridge_generated.io.rs`、`flutter/lib/generated_bridge.dart` 等）**已经提交在仓库里**，直接构建即可，不需要重新生成。不要因为无关改动去重跑 codegen。改了 `#[frb]` 接口才需要按上游配方重新生成。

## Windows x64

```powershell
# 完整流程：Rust 核心 → Go tailcat → flutter build windows → Inno Setup 安装包
pwsh -NoProfile -File tools\build-clean.ps1

# 原生单文件被控端（TailDesk-Host-Native.exe）
pwsh -NoProfile -File tools\build-native-host.ps1

# 便携仅被控版
pwsh -NoProfile -File tools\build-host-portable-exe.ps1
```

`build-clean.ps1` 会先 `. tools\msvc-env.ps1` 注入 MSVC 环境，再 `cargo build --release --lib --features flutter`、`go build` tailcat、`flutter clean` + `pub get` + `flutter build windows`，最后用 `tools\taildesk.iss` 调 ISCC。产物在 `dist\`（仓库外）。

注意：
- 如果 `flutter clean` 报 Access denied，是有旧的 `taildesk.exe` 进程占着 `flutter\build\windows\...\Release` 下的 DLL，先退出那个调试进程（**不要**动 `C:\Program Files\TailDesk\taildesk.exe` 里安装运行的那个）。
- Windows 包**没有代码签名证书，产物是未签名的**。拿到证书后用 `tools\sign-windows-setup.ps1`（设置 `CERT_PFX`+`CERT_PASSWORD` 或 `CERT_THUMBPRINT`）。签名会改文件字节，签完要重新上传 R2 并回填官网哈希。

## Android arm64

Windows 主机（本仓库实际使用的流程）：

```powershell
. tools\env-android-build.ps1          # NDK / clang / perl / libclang 等环境
cargo +stable-x86_64-pc-windows-msvc build --lib --target aarch64-linux-android `
    --locked --release --features flutter
# 把 target\aarch64-linux-android\release\libtaildesk.so、libtailcat.so 和 NDK 的
# libc++_shared.so 复制进 flutter\android\app\src\main\jniLibs\arm64-v8a，并 strip
bash flutter/prepare_android_jni.sh arm64-v8a aarch64-linux-android
python tools\check_android_libs.py --version <版本>   # 校验 .so 内嵌版本串
pwsh -NoProfile -File tools\build_apk_local.ps1        # 打 APK + aapt 校验 + 归档到 dist
```

Linux 主机：`cargo ndk --platform 21 --target aarch64-linux-android build --locked --release --lib --features flutter` 后同样 stage，再 `flutter build apk --release --target-platform android-arm64 --split-per-abi`。细节见 [libs/tailcat-ffi/README.md](libs/tailcat-ffi/README.md)。

> ⚠️ `libtaildesk.so` 必须是从**当前源码**编出来的。`tools/check_android_libs.py` 会检查 `.so` 里的版本串；`build_apk_local.ps1` 也会校验 `aapt` 的 versionName 与 APK 内 `.so` 的版本串。

Android 签名：keystore 放仓库外（默认 `~/.sealdesk/key.properties`，可用 `SEALDESK_KEY_PROPERTIES` 改；**环境变量是历史名，Gradle 里仍叫 `SEALDESK_*`**）。没有签名配置时设置 `SEALDESK_ANDROID_ALLOW_UNSIGNED=1` 可打未签名包。

## Linux x64

```bash
cargo build --locked --release --lib --features flutter,linux-pkg-config,inline
python3 build.py --flutter --skip-cargo
```

`--skip-cargo` 只打包刚编好的库，不要在改了 feature 或 native 产物过期时用。Debian/Ubuntu 下在仓库根生成 `taildesk-<version>.deb`。

## 云端（cloud/cf-worker）

```bash
cd cloud/cf-worker
npm install
npm test                       # 本地 smoke（需 wrangler dev）
npx wrangler d1 execute taildesk-db --remote --file=./schema.sql
npx wrangler r2 object put taildesk-downloads/<文件名> --file <本地路径> --remote
npx wrangler deploy
```

- 绑定：D1 `DB`（`taildesk-db`）、R2 `DOWNLOADS`（`taildesk-downloads`）、静态资源 `public/`。
- 线上账号/令牌不要写进仓库；`wrangler` 登录态在用户目录。
- 接口约定见 `cloud/cf-worker/CONTRACT.md`、`README.md`、`OPERATOR.md`。

## 发版清单

```powershell
python tools\bump_version.py 1.0.0-beta.5   # 同步 Cargo.toml/lock、version.rs、lib.rs、pubspec、iss、site
# 重编原生库（版本串会进 .so）→ APK → Windows setup → Host-Native
python tools\update_site_hashes.py --version 1.0.0-beta.5   # 回填官网 SHA-256 / 大小，并同步 public/
# 上传 R2（setup / apk / Host-Native）→ wrangler deploy → 核对线上接口与官网
```

详见 [tools/VERSION-BUMP-CHECKLIST.md](tools/VERSION-BUMP-CHECKLIST.md)。`bump_version.py` 支持 `x.y.z` 和 `x.y.z-beta.N` 预发布版本号；`taildesk.iss` 里 `MyAppVersion`（带后缀，进文件名）与 `MyAppVersionNumeric`（给 VersionInfoVersion，只接受数字）要一起改。

## 本地检查（提交前）

```powershell
cd flutter; flutter analyze lib; flutter test --no-pub
cargo check --lib --features flutter
cd libs\tailcat-ffi; go vet ./...; go test -count=1 ./...
```

`flutter analyze` 会有一些既有的 info/warning，**error 必须为 0**；测试应全过（`~1 skipped` 是平台条件跳过）。CI 会跑 analyze 与各平台构建，见 [.github/workflows/taildesk-ci.yml](.github/workflows/taildesk-ci.yml)。

## 验证范围

一次成功的库编译不代表 GUI / 手机真机 / 跨 NAT 都可用。Windows、Android arm64 是当前主要验证平台；Linux 包仍为早期版本（0.5.10）；macOS 未发布。发布给用户的包要带上对应的 SHA-256 与源码版本，见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
