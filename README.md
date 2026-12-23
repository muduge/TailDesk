# TailDesk

**简体中文** · [English](#english)

TailDesk 是我们自研的**远程桌面与协助工具**：把远程协助做得更轻、更直接——在 Windows、Android、Linux 上快速连接另一台设备，远程控制、传文件、开终端，或者只把一台电脑设为「被控端」，把连接地址和一次性密码交给对方即可。

## 功能特性

- **远程协助**：远程观看 / 远程控制、文件传输、终端、端口映射
- **本机被控**：显示连接地址、一次性密码与二维码，支持固定密码与安全设置
- **连接方式**：9 位短 ID、扫码连接、完整 `tc…` 地址、`TAILDESK:` 配对码
- **设备管理**：收藏设备、最近设备、全部设备（统一在线状态）
- **云端账号**：登录同步设备、短 ID 注册与解析
- **便携仅被控版**：单个 exe，免安装、零解压、零日志，放 U 盘即可给别人连
- **多平台**：Windows x64、Android arm64、Linux x64

## 数据边界：哪些走云端，哪些不走

连接数据面是点对点的（WireGuard 加密），但**控制面默认由 TailDesk 托管的云端提供**（Cloudflare Worker，`https://taildesk.muduge.cc.cd`）：

| 用途 | 默认去向 | 可以怎么换 |
| --- | --- | --- |
| 账号注册/登录、TOTP、地址簿、设备列表与在线心跳 | TailDesk 托管云端（源码 `cloud/cf-worker/` 在本仓库） | 把 `cloud/cf-worker` 部署到自己的 Cloudflare 账号，客户端填「云端基址」（`taildesk-cloud-url`）指向它 |
| 9 位短 ID 的注册与解析 | 同上（需登录云端账号） | 同上 |
| 打洞失败时的 DERP 中继 | tailcat 公共 DERP（`https://tailcat.dev/derpmap.json`），只转发密文 | 「中继设置」里填自己的 DERP map（见 [docs/DERP.md](docs/DERP.md)） |
| 画面 / 键鼠 / 文件 / 终端 | 端到端 WireGuard，优先 P2P 直连 | — |
| 二维码 / `TAILDESK:` 配对码 | 本地生成、本地解析（内含地址与密码），不经云端 | — |

所以默认配置下，**账号、地址簿与设备元数据（设备的 `tc` 地址、名称、平台、最后在线时间）会经过 TailDesk 的托管云端**；只有把控制面与 DERP 都换成自己的，才是「数据不出自己的网络」。不登录云端账号时，用完整 `tc…` 地址、`TAILDESK:` 配对码或扫码连接，不需要云端。

## 下载

官网：**https://taildesk.muduge.cc.cd**

- Windows 安装包（`.exe`）
- Android APK（arm64-v8a）
- Linux `.deb`（x64）
- Windows 便携仅被控版（单文件 exe）

## 仓库结构

| 目录 | 说明 |
| --- | --- |
| `flutter/` | Flutter 客户端（Windows / Android / Linux 界面） |
| `src/` | Rust 核心库与原生被控端（`taildesk.dll` / `taildesk_host_native`） |
| `libs/` | 基础库（`hbb_common`、`tailcat` 隧道、`scrap` 采集等） |
| `tools/` | 构建、升版、哈希回填、发布脚本 |
| `cloud/cf-worker/` | 云端 Worker 源码（设备列表、短 ID、地址簿、更新接口） |
| `site/` | 官网源文件（`index.html`） |
| `docs/` | 设计与实现文档 |

## 构建

需要 Rust（stable）、Flutter 3.24.x、Visual Studio Build Tools（MSVC）、Go（tailcat 与打包器）。

```powershell
# Rust 核心
cargo +stable-x86_64-pc-windows-msvc build --release --lib --features flutter
# Flutter 客户端
cd flutter
flutter build windows --release
# 原生单文件被控端
cargo +stable-x86_64-pc-windows-msvc build --release --bin taildesk_host_native
```

完整的一键构建脚本见 `tools/build-clean.ps1`、`tools/build_apk_local.ps1`、`tools/build-native-host.ps1`、`tools/build-host-portable-exe.ps1`。平台细节、依赖与签名说明见 [BUILDING.md](BUILDING.md)。

## 参与贡献

欢迎贡献！提交前请先读 [CONTRIBUTING](docs/CONTRIBUTING-ZH.md)（[English](docs/CONTRIBUTING.md)）和 [SECURITY](docs/SECURITY.md)。

## 开源说明

TailDesk 基于开源项目 **RustDesk**（AGPL-3.0）等演进而来，并在此基础上做了大量自有功能与界面改造（TailDesk 品牌、桌面与移动端新 UI、短 ID、扫码连接、设备背景、便携及原生单文件被控端、云端账号与设备同步等）。项目保留并遵循 **AGPL-3.0** 许可证，详见 `LICENCE`；上游版权归其原作者所有。

---

## English

**TailDesk** is our own remote desktop & assistance tool, built to make remote help simple and direct: connect to another machine on Windows, Android or Linux for remote control, file transfer, a terminal — or just put a computer in **host-only mode** and hand its address and one-time password to the person who needs access.

### Highlights

- Remote view / control, file transfer, terminal, port forwarding
- Host mode with connection address, one-time password, QR code, fixed password & security options
- Connect via 9-digit short ID, QR scan, full `tc…` address or `TAILDESK:` pairing code
- Favorites / recent / all devices with unified online status
- Cloud account with device sync, short-ID registration & resolution
- **Portable host-only edition**: a single `.exe`, no install, no extraction, no logs — runs from a USB drive
- Platforms: Windows x64, Android arm64, Linux x64

### Data boundary: what goes through the cloud

The session data plane is peer-to-peer (WireGuard-encrypted), but the **control plane defaults to TailDesk's hosted Cloudflare Worker** (`https://taildesk.muduge.cc.cd`):

- **Goes to the hosted cloud by default**: account sign-up/login, TOTP, address book, device list and online heartbeat (device metadata: the `tc…` address, name, platform, last-seen — the cloud never carries session content); 9-digit short-ID registration and resolution (requires a cloud account).
- **Does not go through the cloud**: the remote desktop stream, keyboard/mouse, file transfer, terminal (end-to-end WireGuard, direct P2P first); QR codes and `TAILDESK:` pairing codes (generated and parsed locally).
- **Relay fallback (DERP)**: the public tailcat DERP map (`https://tailcat.dev/derpmap.json`) is used when NAT traversal fails; it only forwards ciphertext.

**Self-hosting**: deploy `cloud/cf-worker` to your own Cloudflare account, set the client's cloud base URL (`taildesk-cloud-url`) to it, and point 「中继设置」/ DERP map to your own relay — then account, address-book, device metadata and relay traffic stay on your own infrastructure. Without self-hosting, "data stays in your own network" does **not** hold.

### Download

Website: **https://taildesk.muduge.cc.cd**

### Repository layout

`flutter/` (UI for Windows / Android / Linux) · `src/` (Rust core & native host binary) · `libs/` (hbb_common, tailcat tunnel, scrap capture, …) · `tools/` (build & release scripts) · `cloud/cf-worker/` · `site/` · `docs/`

### License

TailDesk is derived from the open-source **RustDesk** project (AGPL-3.0) with extensive original additions (TailDesk branding, new desktop & mobile UI, short IDs, QR connect, device wallpapers, portable & native single-file host exe, cloud account & device sync). It remains licensed under **AGPL-3.0** — see `LICENCE`. Upstream copyright belongs to its original authors.
