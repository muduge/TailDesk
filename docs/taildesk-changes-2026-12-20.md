# TailDesk 近期修改记录

整理日期为 2026 年 12 月 20 日，项目版本为 0.7.3。本文只记录本轮排查中实际修改的内容。工作区原有的网络故障切换、云端短 ID 服务、移动端界面重构和原生仅被控版等改动未计入。

## Windows 完整版「本机被控」页面闪烁

用户反馈页面经常闪动。排查时发现，页面每秒轮询一次，中继延迟等数据变化时会触发重建。连接信息顶部的预设密码检查会重新发起异步请求。原先每次等待结果时都会插入加载圈，检查结束后又移除，导致下方内容短暂下移。

组件测试复现了这一现象。刷新前「连接地址」的纵坐标为 0，刷新第一帧变成 36，单位为 Flutter 逻辑像素。修复后两次位置相同。

- 在 `flutter/lib/common.dart` 中移除等待期间的加载圈。首次检查暂无结果时不占位，后续检查期间沿用上次结果。仍执行密码检查，并保留安全警告和错误提示。
- 完整版、紧凑被控页和旧桌面首页共用该提示组件。轮询频率、中继延迟显示和二维码有效期均未改变。
- 在 `flutter/test/taildesk_home_page_test.dart` 中增加刷新前后位置断言。该测试覆盖了已复现的布局跳动，Windows 整页是否还有其他闪烁原因仍需实测。

## 界面文字和字号

在 `flutter/lib/desktop/ui/pages/host/host_page.dart` 中，将副标题改为「只向信任的人提供连接信息」，简化完整地址、局域网和中继说明。共享开关下方改为提示用户查看当前授权方式，避免在「点击确认」模式下仍提示必须使用密码。

| 文字位置 | 原字号 | 调整后字号 |
| --- | ---: | ---: |
| 完整版短 ID | 30 | 22 |
| 桌面安全设置字段名 | 12.5 | 14 |
| 桌面下拉菜单选项及选中值 | 13 | 14 |

安全设置使用 `flutter/lib/common/taildesk_share_settings.dart` 中的桌面分支，Windows、Linux 和 macOS 共用。移动端安全设置字号及紧凑版短 ID 字号保持原样。`flutter/test/taildesk_share_state_test.dart` 在 184 逻辑像素宽的侧栏中检查字段名和选中值的字号，并检查文字是否被截断。

## 短 ID 显示

原格式化函数会删除所有非数字字符，导致 `tc541579947` 被显示成 `541 579 947`。在 `flutter/lib/common/taildesk_short_id_format.dart` 中复用已有的短 ID 识别规则，仅对去掉空白和连字符后恰好为 9 位数字的输入分组。其他输入原样显示。

回归用例位于 `flutter/test/taildesk_connect_target_test.dart`。此次仅调整显示格式，未改动云端解析或连接流程。

## 原生平台兼容性

以下路径均相对于 `flutter/`。Apple 平台保留原有 Bundle ID。Android、macOS 和 iOS 均新增 `taildesk://` 注册并保留 `sealdesk://` 注册，旧链接的端到端处理仍需实测。

| 平台 | 文件 | 改动及原因 |
| --- | --- | --- |
| Linux | `linux/main.cc` | 启动器改为加载 CMake 实际打包的 `libtaildesk.so`，并查找 Rust 导出的 `taildesk_apply_ui_argv`，避免启动失败或遗漏启动参数处理。主入口仍为 `rustdesk_core_main`。 |
| Linux | `linux/my_application.cc` | 统一窗口标题、系统图标名称、主机和鼠标侧键通道，使其与安装包及 Dart 调用方一致。 |
| macOS | `macos/Runner/Configs/AppInfo.xcconfig`、`macos/Runner.xcodeproj/project.pbxproj`、`macos/Runner.xcodeproj/xcshareddata/xcschemes/Runner.xcscheme`、`macos/Runner/Base.lproj/MainMenu.xib` | 将产物名称与打包脚本要求的 `TailDesk.app` 对齐，同步菜单和窗口引用的 Swift 模块名。 |
| macOS | `macos/Runner/MainFlutterWindow.swift`、`macos/Runner/PermissionGuide.swift` | 将主机通道改为 `com.runseal.taildesk/host`，权限引导回调改为 Rust 实际导出的 `taildesk_set_permission_guide_handler`。 |
| iOS | `ios/Runner.xcodeproj/project.pbxproj` | 将静态库引用改为 Cargo 产出的 `libtaildesk.a`。 |
| Apple 平台 | `macos/Runner/Info.plist`、`ios/Runner/Info.plist` | 补充新协议注册，并更新 iOS 应用显示名称。 |
| Android | `android/app/src/main/AndroidManifest.xml`、`android/app/src/main/res/values/strings.xml` | 补充新协议注册，更新应用名称、辅助功能及前台服务说明。 |
| Android | `android/app/src/main/kotlin/com/muduge/taildesk/` 下的 `BootReceiver.kt`、`FloatingWindowService.kt` | 更新开机提示，悬浮菜单复用已有翻译键，由翻译层替换应用名。 |

## 验证记录

在 Windows 上使用项目匹配的 Flutter 3.24.5 运行以下两组测试，分别通过 51 项和 22 项。命令从仓库根目录执行，要求已有可用的 Flutter 依赖。

```powershell
Set-Location flutter
flutter test --no-pub test/taildesk_home_page_test.dart test/taildesk_connect_target_test.dart
flutter test --no-pub test/taildesk_share_state_test.dart test/desktop_sidebar_test.dart test/android_share_layout_test.dart
```

另外检查了 Android XML、Apple plist、XIB 和 Xcode Scheme 的解析结果，并核对了动态库或静态库名称、Rust 导出符号、Flutter 通道与打包产物名称。以上为静态检查，尚未在各平台完成原生构建和实机验收。

## 实机验收清单

- [ ] Windows 完整版停留在「本机被控」至少两分钟，观察中继延迟和二维码倒计时变化时，连接信息是否跳动。切换预设密码状态，确认安全警告仍能正常显示和消失。
- [ ] Linux 从安装包启动，确认窗口标题和图标正确，测试鼠标侧键及带启动参数的连接。
- [ ] macOS 构建并启动 TailDesk.app，检查菜单、权限引导和相对鼠标模式。
- [ ] iOS 真机构建通过静态库链接，确认桌面显示名正确。
- [ ] Android 检查开机提示、辅助功能说明和悬浮菜单。Android、macOS、iOS 分别测试新旧协议唤起及目标地址传递。
