# tools/ — 构建与发布脚本

Windows 主机上实际使用的脚本快照（PowerShell 7 / Python 3）。脚本里默认的路径是维护者机器的
布局（`D:\taildesk\...`），换机器/换目录时按需改路径即可；逻辑可以直接用。

| 脚本 | 作用 |
| --- | --- |
| `build-clean.ps1` | Windows 全流程：Rust 核心 → Go tailcat → `flutter build windows` → Inno Setup 安装包（`dist\TailDesk-<ver>-setup.exe`） |
| `build-native-host.ps1` | 原生单文件被控端 `TailDesk-Host-Native.exe`（`TAILCAT_STATIC=1`，链接静态 Go c-archive） |
| `build-host-portable-exe.ps1` | 便携仅被控版打包 |
| `env-android-build.ps1` | 注入 Android 交叉编译环境（NDK 28.2、vcpkg、msys perl、libclang 等）——用 `. tools\env-android-build.ps1` 点源 |
| `build_apk_local.ps1` | Android：校验 jniLibs → `flutter build apk` → aapt 校验 versionName → 归档到 `dist` 并打印 SHA-256 |
| `check_android_libs.py` | 校验 `jniLibs/arm64-v8a/libtaildesk.so` 内嵌的版本串 = 当前版本 |
| `msvc-env.ps1` | 找到 VS Build Tools 的 `vcvars64.bat` 并导入 MSVC 环境变量 |
| `taildesk.iss` + `ChineseSimplified.isl` | Inno Setup 6 安装包脚本（`MyAppVersion` 带后缀进文件名；`MyAppVersionNumeric` 给 VersionInfoVersion，只接受数字） |
| `bump_version.py` | 升版本：Cargo.toml/lock、`src/version.rs`、`src/lib.rs` assert、pubspec（build 号 +1）、iss、site → 并同步 `cloud/cf-worker/public/`。支持 `x.y.z` 与 `x.y.z-beta.N` |
| `update_site_hashes.py` | 从 `dist` 读两个安装包的真实大小/SHA-256，回填官网卡片并同步 public |
| `sign-windows-setup.ps1` | 拿到正规代码签名证书后给 setup 签名（`CERT_PFX`+`CERT_PASSWORD`，或 `CERT_THUMBPRINT`）；**当前没有证书，Windows 产物未签名** |
| `shims/make.cmd` | 给需要 `make` 的构建步骤用的垫片（转调 mingw32-make） |
| `VERSION-BUMP-CHECKLIST.md` | 发版检查清单 |

## 依赖 / 约定

- 产物输出到仓库外的 `D:\taildesk\dist\`；官网源是 `site/index.html`，部署副本是 `cloud/cf-worker/public/index.html`（`update_site_hashes.py` 会自动同步）。
- 签名/keystore/token 一律放仓库外（维护者机器上在 `D:\taildesk\secrets\`），不要进版本库。
- 更完整的说明见 [BUILDING.md](../BUILDING.md)。
