// TailDesk 移动端「设置」页（Android）。
//
// 桌面端 SettingsPage 用一条横向 tab 条放 7 个 tab，手机窄屏放不下；这里改成
// 手机上更好点的分组入口：每个 TailDesk 设置分页点进去单独展示（直接复用
// desktop/ui/pages/settings/tab_*.dart 的内容组件），同时保留旧 Android 设置页
// （权限、自启动、悬浮窗、语言主题、硬件解码、录屏、自动更新等）作为
// 「安卓专属设置」入口，避免换 UI 把原有移动端能力弄丢。
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:taildesk/common.dart';
import 'package:taildesk/consts.dart';
import 'package:taildesk/desktop/cloud/taildesk_cloud_api.dart';
import 'package:taildesk/desktop/cloud/taildesk_update.dart';
import 'package:taildesk/desktop/ui/pages/remote/account_dialog.dart';
import 'package:taildesk/desktop/ui/pages/settings/settings_lock.dart';
import 'package:taildesk/desktop/ui/pages/settings/settings_page.dart'
    show SettingsTabId;
import 'package:taildesk/desktop/ui/pages/settings/tab_about.dart';
import 'package:taildesk/desktop/ui/pages/settings/tab_audio.dart';
import 'package:taildesk/desktop/ui/pages/settings/tab_connection.dart';
import 'package:taildesk/desktop/ui/pages/settings/tab_display.dart';
import 'package:taildesk/desktop/ui/pages/settings/tab_general.dart';
import 'package:taildesk/desktop/ui/pages/settings/tab_printer.dart';
import 'package:taildesk/desktop/ui/pages/settings/tab_security.dart';
import 'package:taildesk/desktop/ui/tokens.dart';
import 'package:taildesk/desktop/ui/widgets/common.dart';
import 'package:taildesk/mobile/pages/settings_page.dart' as legacy;
import 'package:taildesk/mobile/pages/mobile_quick_keys_page.dart'
    show openMobileQuickKeysPage;
import 'package:taildesk/mobile/widgets/quick_keys.dart';
import 'package:taildesk/models/platform_model.dart';
import 'package:taildesk/models/server_model.dart';
import 'package:url_launcher/url_launcher.dart';

String mobileSettingsTabTitle(SettingsTabId tab) {
  switch (tab) {
    case SettingsTabId.general:
      return '通用';
    case SettingsTabId.connection:
      return '连接';
    case SettingsTabId.security:
      return '安全与授权';
    case SettingsTabId.display:
      return '显示';
    case SettingsTabId.audio:
      return '音频捕获';
    case SettingsTabId.printer:
      return '打印机';
    case SettingsTabId.about:
      return '关于 TailDesk';
  }
}

/// 打开某个 TailDesk 设置分页（设备页「高级设置」也走这里）。
Future<void> openTailDeskMobileSettingsTab(
    BuildContext context, SettingsTabId tab) {
  return Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => _MobileSettingsTabRoute(tab: tab),
    ),
  );
}

Future<void> _openUpdateUrl(BuildContext context, String url) async {
  final uri = Uri.tryParse(url);
  if (uri == null) return;
  try {
    final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!ok && context.mounted) {
      showToast('无法打开下载链接');
    }
  } catch (_) {
    if (context.mounted) showToast('无法打开下载链接');
  }
}

class TailDeskMobileSettingsPage extends StatefulWidget {
  final Future<void> Function(SettingsTabId tab) onOpenSettingsTab;

  const TailDeskMobileSettingsPage({
    Key? key,
    required this.onOpenSettingsTab,
  }) : super(key: key);

  @override
  State<TailDeskMobileSettingsPage> createState() =>
      _TailDeskMobileSettingsPageState();
}

class _TailDeskMobileSettingsPageState
    extends State<TailDeskMobileSettingsPage> {
  late final Future<String> _versionFuture = bind.mainGetVersion();

  @override
  Widget build(BuildContext context) {
    final p = TdPalette.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const PageHeader(
          title: '设置',
          subtitle: 'TailDesk 偏好与安卓专属设置',
        ),
        Expanded(
          child: ListView(
            padding:
                const EdgeInsets.fromLTRB(TdSpace.page, 4, TdSpace.page, 28),
            children: [
              _accountCard(p),
              const SizedBox(height: 14),
              _updateCard(p),
              const SizedBox(height: 14),
              _desktopSettingsCard(p),
              const SizedBox(height: 14),
              _androidCard(p),
            ],
          ),
        ),
      ],
    );
  }

  // ------------------------------------------------------------ 账号

  Widget _accountCard(TdPalette p) {
    return TdCard(
      title: '云端账号',
      padding: const EdgeInsets.fromLTRB(20, 14, 16, 14),
      child: AnimatedBuilder(
        animation: TailDeskCloudApi.instance,
        builder: (context, _) {
          final api = TailDeskCloudApi.instance;
          final loggedIn = api.isLoggedIn;
          final name = api.usernameSync;
          return Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: p.accentSoft,
                  shape: BoxShape.circle,
                ),
                alignment: Alignment.center,
                child: Icon(
                  loggedIn ? Icons.cloud_done_rounded : Icons.cloud_outlined,
                  size: 18,
                  color: p.accentInk,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      loggedIn ? (name.isEmpty ? '云端账号' : name) : '未登录',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TdFont.label.copyWith(
                        color: p.text,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      loggedIn ? '设备与地址簿会在账号下同步' : '登录后同步账号设备与地址簿',
                      style: TdFont.small.copyWith(color: p.muted),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              TdButton(
                label: loggedIn ? '管理' : '登录 / 注册',
                variant: TdButtonVariant.secondary,
                height: 34,
                onPressed: () => showAccountDialog(context),
              ),
            ],
          );
        },
      ),
    );
  }

  // ------------------------------------------------------------ 软件更新

  Widget _updateCard(TdPalette p) {
    return TdCard(
      title: '软件更新',
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 16),
      child: AnimatedBuilder(
        animation: TailDeskUpdate.instance,
        builder: (context, _) {
          final up = TailDeskUpdate.instance;
          String status;
          Widget action;
          if (up.checking) {
            status = '正在检查更新…';
            action = SizedBox(
              width: 18,
              height: 18,
              child:
                  CircularProgressIndicator(strokeWidth: 2, color: p.accentInk),
            );
          } else if (up.hasUpdate) {
            status = '发现新版本 v${up.latestVersion}';
            action = TdButton(
              label: '下载 APK',
              icon: Icons.system_update_alt_rounded,
              height: 34,
              onPressed: () => _openUpdateUrl(context, up.downloadUrl!),
            );
          } else {
            status = up.error ??
                (up.noReleaseForPlatform ? '当前平台暂未发布安装包' : '已是最新版本');
            action = TdButton(
              label: '检查更新',
              variant: TdButtonVariant.secondary,
              height: 34,
              onPressed: up.checking ? null : () => up.check(),
            );
          }
          final failed = up.error != null && !up.hasUpdate;
          return FutureBuilder<String>(
            future: _versionFuture,
            builder: (context, snap) {
              final version = (snap.data ?? '').trim();
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 36,
                        height: 36,
                        decoration: BoxDecoration(
                          color: p.accentSoft,
                          borderRadius: BorderRadius.circular(9),
                        ),
                        alignment: Alignment.center,
                        child: Icon(Icons.system_update_alt_rounded,
                            size: 18, color: p.accentInk),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              version.isEmpty
                                  ? 'TailDesk'
                                  : 'TailDesk  v$version',
                              style: TdFont.label.copyWith(
                                color: p.text,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              status,
                              style: TdFont.desc.copyWith(
                                color: failed ? p.danger : p.text2,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      action,
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '安装包由 TailDesk 官网提供，点击下载会用系统浏览器打开 APK 链接。',
                    style: TdFont.small.copyWith(color: p.muted),
                  ),
                ],
              );
            },
          );
        },
      ),
    );
  }

  // ------------------------------------------------------------ TailDesk 设置

  Widget _desktopSettingsCard(TdPalette p) {
    final rows = <(SettingsTabId, IconData, String, String)>[];
    if (bind.mainGetBuildinOption(key: kOptionHideGeneralSetting) != 'Y') {
      rows.add(
          (SettingsTabId.general, Icons.tune_rounded, '通用', '主题、语言、启动与界面行为'));
    }
    rows.add(
        (SettingsTabId.connection, Icons.lan_outlined, '连接', '中继、网络与连接选项'));
    if (!isWeb &&
        !isIOS &&
        !bind.isOutgoingOnly() &&
        !bind.isDisableSettings() &&
        bind.mainGetBuildinOption(key: kOptionHideSecuritySetting) != 'Y') {
      rows.add((
        SettingsTabId.security,
        Icons.verified_user_outlined,
        '安全与授权',
        '访问方式、密码与权限'
      ));
    }
    if (!bind.isIncomingOnly()) {
      rows.add((
        SettingsTabId.display,
        Icons.desktop_windows_outlined,
        '显示',
        '画质、编解码与显示选项'
      ));
    }
    if (!isWeb) {
      rows.add(
          (SettingsTabId.audio, Icons.mic_none_rounded, '音频捕获', '麦克风与音频设备'));
    }
    if (isWindows &&
        !bind.isDisableSettings() &&
        bind.mainGetBuildinOption(key: kOptionHideRemotePrinterSetting) !=
            'Y') {
      rows.add((SettingsTabId.printer, Icons.print_outlined, '打印机', '远程打印选项'));
    }
    rows.add((
      SettingsTabId.about,
      Icons.info_outline_rounded,
      '关于 TailDesk',
      '版本、构建信息与软件更新'
    ));

    return TdCard(
      title: 'TailDesk 设置',
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < rows.length; i++) ...[
            if (i > 0) const TdDivider(),
            _navTile(
              p,
              icon: rows[i].$2,
              title: rows[i].$3,
              description: rows[i].$4,
              onTap: () => widget.onOpenSettingsTab(rows[i].$1),
            ),
          ],
        ],
      ),
    );
  }

  // ------------------------------------------------------------ 安卓专属

  Widget _androidCard(TdPalette p) {
    final quickKeys = tailDeskLoadQuickKeys(
        mac: gFFI.ffiModel.pi.platform == kPeerPlatformMacOS);
    return TdCard(
      title: '安卓专属',
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          _navTile(
            p,
            icon: Icons.keyboard_alt_outlined,
            title: '横屏快捷键',
            description: '横屏会话键盘面板的快捷键，当前 ${quickKeys.length} 条',
            onTap: () async {
              await openMobileQuickKeysPage(context);
              // 编辑页返回后刷新这里的「当前 N 条」。
              if (mounted) setState(() {});
            },
          ),
          const TdDivider(),
          _navTile(
            p,
            icon: Icons.android_rounded,
            title: '安卓权限与系统设置',
            description: '权限、自启动、悬浮窗、语言主题、硬件解码、录屏与自动更新',
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => const _LegacyMobileSettingsRoute(),
              ),
            ),
          ),
          if (!isIOS) ...[
            const TdDivider(),
            _navTile(
              p,
              icon: Icons.lock_outline_rounded,
              title: '被控权限与当前连接',
              description: '屏幕采集、输入控制、文件传输、音频与剪贴板，以及接入请求',
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const _MobileHostAccessRoute(),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _navTile(
    TdPalette p, {
    required IconData icon,
    required String title,
    required String description,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 13),
        child: Row(
          children: [
            Icon(icon, size: 20, color: p.text2),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(title,
                      style: TdFont.label.copyWith(
                          color: p.text, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 3),
                  Text(description,
                      style: TdFont.desc.copyWith(color: p.text2)),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Icon(Icons.chevron_right_rounded, size: 18, color: p.muted),
          ],
        ),
      ),
    );
  }
}

// --------------------------------------------------------------------- 通用二级页外壳

class _MobilePageHeader extends StatelessWidget {
  final String title;
  const _MobilePageHeader({Key? key, required this.title}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final p = TdPalette.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          height: 50,
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Row(
            children: [
              IconButton(
                tooltip: '返回',
                onPressed: () => Navigator.of(context).maybePop(),
                icon: Icon(Icons.arrow_back_rounded, color: p.text2),
              ),
              const SizedBox(width: 2),
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TdFont.panelTitle.copyWith(color: p.text),
                ),
              ),
            ],
          ),
        ),
        Divider(height: 1, thickness: 1, color: p.line),
      ],
    );
  }
}

class _MobileSettingsTabRoute extends StatefulWidget {
  final SettingsTabId tab;
  const _MobileSettingsTabRoute({Key? key, required this.tab})
      : super(key: key);

  @override
  State<_MobileSettingsTabRoute> createState() =>
      _MobileSettingsTabRouteState();
}

class _MobileSettingsTabRouteState extends State<_MobileSettingsTabRoute> {
  late final ValueNotifier<bool> _lock = createSettingsLock();

  @override
  void dispose() {
    _lock.dispose();
    super.dispose();
  }

  Widget _content() {
    switch (widget.tab) {
      case SettingsTabId.general:
        return const GeneralTab();
      case SettingsTabId.connection:
        return ConnectionTab(lock: _lock);
      case SettingsTabId.security:
        return SecurityTab(lock: _lock);
      case SettingsTabId.display:
        return const DisplayTab();
      case SettingsTabId.audio:
        return const AudioTab();
      case SettingsTabId.printer:
        return const PrinterTab();
      case SettingsTabId.about:
        return const AboutTab();
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = TdPalette.of(context);
    return Scaffold(
      backgroundColor: p.surface,
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _MobilePageHeader(title: mobileSettingsTabTitle(widget.tab)),
            Expanded(child: _content()),
          ],
        ),
      ),
    );
  }
}

class _LegacyMobileSettingsRoute extends StatelessWidget {
  const _LegacyMobileSettingsRoute({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final p = TdPalette.of(context);
    return Scaffold(
      backgroundColor: p.surface,
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const _MobilePageHeader(title: '安卓设置'),
            Expanded(
              child: Theme(
                data: Theme.of(context).copyWith(
                  scaffoldBackgroundColor: p.surface,
                ),
                child: legacy.SettingsPage(),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// --------------------------------------------------------------------- 被控权限与连接

class _MobileHostAccessRoute extends StatelessWidget {
  const _MobileHostAccessRoute({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final p = TdPalette.of(context);
    return Scaffold(
      backgroundColor: p.surface,
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const _MobilePageHeader(title: '被控权限与当前连接'),
            Expanded(
              child: AnimatedBuilder(
                animation: gFFI.serverModel,
                builder: (context, _) {
                  final model = gFFI.serverModel;
                  final audioSupported = androidVersion >= 30;
                  return ListView(
                    padding: const EdgeInsets.fromLTRB(
                        TdSpace.page, 16, TdSpace.page, 28),
                    children: [
                      TdCard(
                        title: '权限',
                        padding: EdgeInsets.zero,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            TdSwitchRow(
                              label: '屏幕采集',
                              description: model.isStart
                                  ? '共享服务运行中，关闭会停止本机共享'
                                  : '打开后由系统录屏弹窗授权，并启动共享服务',
                              value: model.mediaOk,
                              enabled: model.mediaOk == model.isStart,
                              onChanged: (_) async {
                                try {
                                  await model.toggleService();
                                } catch (_) {
                                  if (context.mounted) {
                                    showToast(translate(
                                        'Operation failed, please try again'));
                                  }
                                }
                              },
                            ),
                            const TdDivider(),
                            TdSwitchRow(
                              label: '输入控制',
                              description: '允许对方用键鼠控制这台设备',
                              value: model.inputOk,
                              onChanged: (_) async {
                                try {
                                  await model.toggleInput();
                                } catch (_) {}
                              },
                            ),
                            const TdDivider(),
                            TdSwitchRow(
                              label: '文件传输',
                              description: '允许对方访问本机文件工作区',
                              value: model.fileOk,
                              onChanged: (_) async {
                                try {
                                  await model.toggleFile();
                                } catch (_) {}
                              },
                            ),
                            const TdDivider(),
                            if (audioSupported)
                              TdSwitchRow(
                                label: '音频捕获',
                                description: '允许对方听到这台设备的声音',
                                value: model.audioOk,
                                onChanged: (_) async {
                                  try {
                                    await model.toggleAudio();
                                  } catch (_) {}
                                },
                              )
                            else
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: TdSpace.rowL,
                                    vertical: TdSpace.rowV2),
                                child: Text(
                                  translate('android_version_audio_tip'),
                                  style: TdFont.desc.copyWith(color: p.muted),
                                ),
                              ),
                            const TdDivider(),
                            TdSwitchRow(
                              label: '剪贴板',
                              description: '允许与对方双向同步剪贴板文本',
                              value: model.clipboardOk,
                              onChanged: (_) async {
                                try {
                                  await model.toggleClipboard();
                                } catch (_) {}
                              },
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 18),
                      _connectionsCard(p, model),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _connectionsCard(TdPalette p, ServerModel model) {
    final clients =
        model.clients.where((c) => !c.disconnected).toList(growable: false);
    return TdCard(
      title: '当前连接 (${clients.length})',
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (clients.isEmpty)
            Padding(
              padding:
                  const EdgeInsets.fromLTRB(TdSpace.rowL, 8, TdSpace.rowL, 16),
              child: Text(
                '还没有设备连接这台设备',
                style: TdFont.desc.copyWith(color: p.muted),
              ),
            ),
          for (var i = 0; i < clients.length; i++) ...[
            if (i > 0) const TdDivider(),
            _clientRow(p, model, clients[i]),
          ],
        ],
      ),
    );
  }

  Widget _clientRow(TdPalette p, ServerModel model, dynamic client) {
    final kind =
        client.isFileTransfer ? '文件传输' : (client.isViewCamera ? '摄像头' : '远程协助');
    final title = client.name.isNotEmpty
        ? client.name
        : (client.peerId.isNotEmpty ? client.peerId : '未知设备');
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 16, 12),
      child: Row(
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: p.subtle,
              shape: BoxShape.circle,
            ),
            alignment: Alignment.center,
            child: Icon(
              client.isFileTransfer
                  ? Icons.folder_outlined
                  : Icons.mobile_screen_share_rounded,
              size: 18,
              color: p.text2,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TdFont.label.copyWith(color: p.text)),
                const SizedBox(height: 2),
                Text('$kind · ${client.authorized ? '已授权' : '等待确认'}',
                    style: TdFont.small.copyWith(color: p.muted)),
              ],
            ),
          ),
          const SizedBox(width: 8),
          if (client.authorized)
            TdButton(
              label: '断开',
              variant: TdButtonVariant.dangerOutline,
              height: 32,
              onPressed: () {
                bind.cmCloseConnection(connId: client.id);
                gFFI.invokeMethod('cancel_notification', client.id);
              },
            )
          else ...[
            TdButton(
              label: '忽略',
              variant: TdButtonVariant.ghost,
              height: 32,
              onPressed: () => model.sendLoginResponse(client, false),
            ),
            const SizedBox(width: 6),
            if (model.approveMode != 'password')
              TdButton(
                label: '接受',
                height: 32,
                onPressed: () => model.sendLoginResponse(client, true),
              ),
          ],
        ],
      ),
    );
  }
}
