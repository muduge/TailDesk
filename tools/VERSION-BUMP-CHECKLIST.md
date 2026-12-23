# TailDesk 改版本号同步清单（0.8.0 审查产出，供下次直接用）

以 `D:\taildesk\app\Cargo.toml` 的 `version` 为唯一源头。目标版本记作 `X.Y.Z`，Flutter build 号记作 `B`（每次发布 +1；0.8.0 时为 2045）。

## 1. 必须同步修改的位置

| # | 文件 | 位置/匹配串 | 示例（0.8.0） |
|---|---|---|---|
| 1 | `D:\taildesk\app\Cargo.toml` | 第 3 行 `version = "..."` | `version = "0.8.0"` |
| 2 | `D:\taildesk\app\Cargo.lock` | `name = "rustdesk-portable-packer"` 下一行的 `version` | `version = "0.8.0"` |
| 3 | `D:\taildesk\app\Cargo.lock` | `name = "taildesk"` 下一行的 `version` | `version = "0.8.0"` |
| 4 | `D:\taildesk\app\libs\portable\Cargo.toml` | 第 3 行 `version` | `version = "0.8.0"` |
| 5 | `D:\taildesk\app\src\version.rs` | 第 1 行 `VERSION`（由 build.rs 自动生成，可交给 cargo 重写） | `pub const VERSION: &str = "0.8.0";` |
| 6 | `D:\taildesk\app\src\lib.rs` | 第 40 行 `assert_eq!(super::VERSION, "...")` | `assert_eq!(super::VERSION, "0.8.0");` |
| 7 | `D:\taildesk\app\flutter\pubspec.yaml` | 第 19 行 `version: X.Y.Z+B` | `version: 0.8.0+2045` |
| 8 | `D:\taildesk\tools\taildesk.iss` | 第 9 行 `#define MyAppVersion "..."` | `#define MyAppVersion "0.8.0"` |
| 9 | `D:\taildesk\site\index.html` | 全部 `0.8.0`（13 处：958,978,991,1002,1014,1228,1395,1397,1404,1413,1439,1440,1453） | 导航/hero/下载区/文件名/Android 卡片 |
| 10 | `D:\taildesk\site\index.html` | Windows SHA-256（1420、1425）与大小（1414） | 构建后回填，两处哈希同改 |
| 11 | `D:\taildesk\site\index.html` | Android SHA-256（1446、1451）与大小（1440） | 构建后回填，两处哈希同改 |
| 12 | `D:\taildesk\site\index.html` | Host-Native 大小（1498）、SHA-256（1504、1509） | 该文件无版本号，必须重建并核对内嵌版本 |
| 13 | `D:\taildesk\cloud\cf-worker\public\index.html` | 整份复制 `site\index.html` | 两份必须字节一致（0.8.0 时 SHA-256 `a7da7cec…3e77`） |
| 14 | R2 桶 `taildesk-downloads` | 对象名 `TailDesk-X.Y.Z-setup.exe`、`TailDesk-X.Y.Z-android-arm64.apk` | 文件名必须匹配 `releases.js` 正则 |

`site\index.html` 中 Linux 卡片（现 1468-1489）只在真正发布 Linux 包时才改；不发布则保留 `0.5.10` 与“暂未更新”。

## 2. 不要手改（自动派生）

- `app\src\version.rs` 的 `BUILD_DATE`：`libs\hbb_common\src\lib.rs:218-243` 的 `gen_version()` 在每次构建时写入当前本地时间；无法也不应同步。
- `app\flutter\android\local.properties` 的 `flutter.versionName/versionCode`
- `app\flutter\windows\flutter\ephemeral\generated_config.cmake`、`flutter\macos\Flutter\ephemeral\Flutter-Generated.xcconfig`
- `app\flutter\android\app\build.gradle` 的 versionCode/versionName（读 local.properties）
- `cloud\cf-worker\src\releases.js`（从 R2 文件名解析版本，无硬编码）

## 3. 自动生成/需重建并回填的产物

- `dist\TailDesk-X.Y.Z-setup.exe`（Inno 输出；`VersionInfo.FileVersion` 应为 X.Y.Z）
- `dist\TailDesk-X.Y.Z-android-arm64.apk`（versionName X.Y.Z，versionCode B；TailDesk 证书签名）
- `dist\TailDesk-Host-Native.exe`（官网固定文件名，必须重建并确认内嵌版本 = X.Y.Z；0.8.0 时发现仍是 0.6.6）
- `dist\TailDesk-X.Y.Z-linux-x64.deb`（如发布）

## 4. 当前 bump 脚本的缺口（bump_080.py）

- 只改 `site\index.html`，不复制到 `cloud\cf-worker\public\index.html`
- 不更新 SHA-256、不更新文件大小、不处理 Host-Native
- 下次升版请改用覆盖上表 1–14 的脚本，并在末尾断言两份 index.html 相同
