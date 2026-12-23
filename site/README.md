# TailDesk 官网落地页

TailDesk 的单页静态官网，无构建步骤、无外部依赖，离线可以直接打开。

## 文件

| 文件 | 说明 |
|---|---|
| `index.html` | 完整落地页：内联 CSS 与 JS、内联 SVG 图标，不引用 CDN、外部字体或第三方脚本 |
| `icon.png` | 品牌图标，来自 `app/res/taildesk-icon.png`（1024×1024），同时用作 favicon 与页面 Logo |
| `og-image.png` | 分享图，1200×630，由 Pillow 绘制 |
| `README.md` | 本说明 |

## 本地预览

在 `D:\taildesk\site` 目录执行：

```powershell
D:\py\python\python.exe -m http.server 8787 --bind 127.0.0.1
```

然后打开 <http://127.0.0.1:8787/>。也可以直接双击 `index.html`，页面在 `file://` 下同样可用。

## 部署

- 将本目录下的 `index.html`、`icon.png`、`og-image.png` 放在站点根目录（`README.md` 不必上传）。
- 页面里的 canonical / Open Graph 地址按站点根路径 `https://taildesk.muduge.cc.cd/` 编写，部署在根路径即可直接生效。
- 下载按钮统一指向 Worker 提供的安装包地址，不由静态站点保存安装包：

  `https://taildesk.muduge.cc.cd/download/TailDesk-0.5.10-setup.exe`

- 不要给 `icon.png`、`og-image.png` 改名；`og-image.png` 的绝对地址写在 `<meta property="og:image">` 与 `<meta name="twitter:image">` 中。

## 页面结构

1. 顶部导航：Logo、锚点（功能 / 上手 / 连接路径 / 安全 / 下载 / 关于）、下载按钮
2. Hero：主标题「远程桌面，不装 VPN。」、核心卖点、下载 / GitHub / 自建说明入口、CSS 绘制的应用界面示意
3. 功能网格：8 张卡片（P2P 直连优先、地址即凭证、局域网自动发现、DERP 中继兜底、账号与地址簿、粘贴扫码连接、文件 / 终端 / TCP 隧道、开源可自建）
4. 上手：安装 → 分享 tc 地址 → 对方粘贴连接
5. 连接路径：P2P 优先与 DERP 兜底两条路径示意
6. 安全：WireGuard、三种放行方式、TOTP、自控数据面
7. 下载：Windows 安装包按钮、版本 / 大小与 SHA-256 校验值
8. 关于：RustDesk + tailcat + AGPL-3.0，以及自建入口
9. 页脚：导航、资源、许可与版权

## 设计与实现

- **主色**：近黑背景 `#050506`，白色文字 `#f6f7f9`，蓝色点缀 `#5ea2ff` / `#3c7dff`，绿色仅用于在线与连接状态。
- **字体**：`Inter` 优先的系统字体栈；代码与 tc 地址使用系统等宽字体栈；不加载外部字体。
- **动效**：`IntersectionObserver` 实现滚动淡入（通过 `opacity + translate`，不干扰卡片 hover 的 `transform`）；`prefers-reduced-motion: reduce` 下直接显示全部内容并停用位移动画。
- **交互**：吸顶导航在滚动后加毛玻璃背景；滚动时高亮当前区块；SHA-256 支持一键复制（Clipboard API 不可用时退回 `execCommand`）。
- **响应式**：在 1440 / 1024 / 768 / 390 / 360 / 320 宽度下均已检查，无横向溢出。

## 维护提示

- 版本升级时同步修改：`index.html` 中的版本号、文件名、安装包地址、文件大小、SHA-256（出现在 `data-copy` 与 `.hash-code` 两处）。
- 当前页面的 SHA-256 对应构建产物：`D:\taildesk\dist\TailDesk-0.5.10-setup.exe`（26,251,915 字节，约 25.0 MB）：

  `de9d851c8e0cca4f0d2114bcb31eaf26155daf2f8a079abd5d851e31874d4ca0`

  如果安装包重新构建，请用 `Get-FileHash` 重新计算并替换。
- GitHub 链接目前指向公开的上游仓库 `https://github.com/runseal-labs/sealdesk`（`app/Cargo.toml` 里的 `runseal-labs/taildesk` 尚不可公开访问）；源码仓库转为公开后，统一替换页面中的 GitHub 链接即可。
- 页面文案避免「最」「第一」「唯一」等绝对化用语。
