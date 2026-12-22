// TailDesk 移动端（Android）主壳：与桌面端 TailDeskMainPage 同一套视觉与页面语言，
// 但按手机触屏/窄屏重新组织导航：
//   * 顶部品牌栏 + 抽屉（镜像桌面侧栏：远程控制/收藏设备/本机被控/附近设备/最近设备/全部设备/账号）
//   * 底部 5 个一级入口：设备 / 远程控制 / 本机被控 / 附近设备 / 设置
//   * 直接复用 desktop/ui 下的页面（RemotePage / FavoritesPage / AllDevicesPage /
//     DeviceDetailPage / HostPage / LanPage），这些页面只用 Material + FFI，不依赖
//     window_manager / desktop_multi_window，Android 可以直接渲染。
//   * 桌面页面里点设备会写 TailDeskMainController.nav = 5，本壳监听它并打开
//     移动版「设备详情」页，保持与桌面一致的交互路径。
import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:taildesk/common.dart';
import 'package:taildesk/common/device_online.dart';
import 'package:taildesk/common/formatter/id_formatter.dart';
import 'package:taildesk/consts.dart';
import 'package:taildesk/desktop/cloud/taildesk_cloud_api.dart';
import 'package:taildesk/desktop/cloud/taildesk_short_id.dart';
import 'package:taildesk/desktop/cloud/taildesk_update.dart';
import 'package:taildesk/desktop/pages/desktop_home_page.dart'
    show setPasswordDialog;
import 'package:taildesk/desktop/pages/taildesk_main_page.dart'
    show TailDeskMainController;
import 'package:taildesk/desktop/ui/pages/host/host_page.dart';
import 'package:taildesk/desktop/ui/pages/lan/lan_page.dart';
import 'package:taildesk/desktop/ui/pages/remote/account_dialog.dart';
import 'package:taildesk/desktop/ui/pages/remote/all_devices_page.dart';
import 'package:taildesk/desktop/ui/pages/remote/device_detail_page.dart';
import 'package:taildesk/desktop/ui/pages/remote/device_selection.dart';
import 'package:taildesk/desktop/ui/pages/remote/favorites_page.dart';
import 'package:taildesk/desktop/ui/pages/remote/remote_page.dart';
import 'package:taildesk/desktop/ui/pages/settings/settings_page.dart'
    show SettingsTabId;
import 'package:taildesk/desktop/ui/tokens.dart';
import 'package:taildesk/desktop/ui/widgets/common.dart';
import 'package:taildesk/desktop/ui/widgets/inputs.dart'
    show DeviceListItem, TdSegmented;
import 'package:taildesk/mobile/pages/server_page.dart' show checkService;
import 'package:taildesk/mobile/pages/taildesk_mobile_settings_page.dart';
import 'package:taildesk/mobile/taildesk_scan.dart';
import 'package:taildesk/models/platform_model.dart';
import 'package:url_launcher/url_launcher.dart';

class TailDeskMobileShell extends StatefulWidget {
  const TailDeskMobileShell({Key? key}) : super(key: key);

  @override
  State<TailDeskMobileShell> createState() => _TailDeskMobileShellState();
}

class _TailDeskMobileShellState extends State<TailDeskMobileShell>
    with WidgetsBindingObserver {
  late final TailDeskMainController _controller;
  bool _ownsTag = false;
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();

  /// 0 设备 / 1 远程控制 / 2 本机被控 / 3 附近设备 / 4 设置
  int _tab = 0;

  /// 「设备」页内的分段：0 最近 / 1 收藏 / 2 全部
  int _devSeg = 0;
  bool _detailOpen = false;

  @override
  void initState() {
    super.initState();
    // 与桌面 TailDeskMainPage 相同的控制器/状态登记：收藏页、全部设备页通过
    // Get.find<TailDeskMainController>().nav = 5 跳转到设备详情。
    _controller = TailDeskMainController();
    Get.put<TailDeskMainController>(_controller);
    _controller.nav.addListener(_onControllerNav);
    WidgetsBinding.instance.addObserver(this);
    if (!Get.isRegistered<RxBool>(tag: 'stop-service')) {
      Get.put<RxBool>(
        RxBool(bind.mainGetOptionSync(key: kOptionStopService) == 'Y'),
        tag: 'stop-service',
      );
      _ownsTag = true;
    }
    // 云端「我的设备」在线心跳（与桌面 TailDeskMainPage 一致）。
    TailDeskCloudApi.instance.startHeartbeat(
      deviceIdProvider: () async =>
          (await bind.mainGetOption(key: 'tailcat-addr')).trim(),
      nameProvider: () => Platform.localHostname,
      platformProvider: () => Platform.operatingSystem,
    );
    // Android / 移动端启动即尝试领取本机短 ID（失败静默，登录后自动重试）。
    TailDeskShortId.instance.ensureClaimed();
    if (isAndroid) {
      // 旧移动首页在进入时做的两件事：同步 Android 前台服务状态 + 读取权限状态。
      try {
        checkService();
      } catch (_) {}
      try {
        gFFI.serverModel.checkAndroidPermission();
      } catch (_) {}
    }
    // 启动后自动检查一次 TailDesk 自更新（受设置里「启动时检查更新」开关控制）。
    if (mainGetLocalBoolOptionSync(kOptionEnableCheckUpdate)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        TailDeskUpdate.instance.check();
      });
    }
  }

  void _onControllerNav() {
    if (!mounted) return;
    final v = _controller.nav.value;
    if (v == 5) {
      // 先复位，保证下一次点设备还能触发监听。
      _controller.nav.value = 0;
      setState(() {
        _tab = 0;
        _detailOpen = true;
      });
    } else if (v == 6) {
      _controller.nav.value = 0;
      setState(() {
        _tab = 4;
        _detailOpen = false;
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      shouldBeBlocked(RxBool(false), canBeBlocked);
    }
  }

  @override
  void dispose() {
    TailDeskCloudApi.instance.stopHeartbeat();
    WidgetsBinding.instance.removeObserver(this);
    _controller.nav.removeListener(_onControllerNav);
    _controller.dispose();
    if (_ownsTag && Get.isRegistered<RxBool>(tag: 'stop-service')) {
      Get.delete<RxBool>(tag: 'stop-service');
    }
    super.dispose();
  }

  void _go(int tab, {int? seg}) {
    setState(() {
      _tab = tab;
      if (seg != null) _devSeg = seg;
      _detailOpen = false;
    });
  }

  void _openDetailFromPeer(dynamic peer) {
    final name = peer.alias.isNotEmpty
        ? peer.alias
        : (peer.hostname.isNotEmpty ? peer.hostname : formatID(peer.id));
    TailDeskDeviceSelection.instance.select(
      id: peer.id,
      name: name,
      platform: peer.platform,
      online: isPeerOnlineAnywhere(peer),
    );
    setState(() {
      _detailOpen = true;
      _tab = 0;
    });
  }

  Future<void> _openSettingsTab(SettingsTabId tab) {
    return openTailDeskMobileSettingsTab(context, tab);
  }

  Future<void> _openScanner() => scanAndConnectTailDesk(context);

  @override
  Widget build(BuildContext context) {
    final p = TdPalette.of(context);
    if (bind.isIncomingOnly()) {
      // 仅被控模式：只显示被控页，不提供主动连接入口。
      return Scaffold(
        backgroundColor: p.surface,
        body: SafeArea(
          child: HostPage(
            onOpenSettings: bind.isDisableSettings()
                ? null
                : () => _openSettingsTab(SettingsTabId.security),
            openSetPassword: setPasswordDialog,
          ),
        ),
      );
    }
    return WillPopScope(
      onWillPop: () async {
        if (_detailOpen) {
          setState(() => _detailOpen = false);
          return false;
        }
        if (_scaffoldKey.currentState?.isDrawerOpen ?? false) {
          _scaffoldKey.currentState?.closeDrawer();
          return false;
        }
        if (_tab != 0) {
          setState(() => _tab = 0);
          return false;
        }
        return true;
      },
      child: Scaffold(
        key: _scaffoldKey,
        backgroundColor: p.surface,
        drawer: _drawer(context),
        bottomNavigationBar: _detailOpen ? null : _bottomBar(p),
        body: SafeArea(
          top: true,
          bottom: false,
          child: _detailOpen
              ? _detailView(p)
              : Column(
                  children: [
                    _topBar(p),
                    Expanded(
                      child: IndexedStack(
                        index: _tab,
                        sizing: StackFit.expand,
                        children: [
                          _devicesTab(p),
                          RemotePage(onScan: _openScanner),
                          if (isIOS)
                            const SizedBox.shrink()
                          else
                            HostPage(
                              onOpenSettings: bind.isDisableSettings()
                                  ? null
                                  : () => _openSettingsTab(SettingsTabId.security),
                              openSetPassword: setPasswordDialog,
                            ),
                          const LanPage(),
                          TailDeskMobileSettingsPage(
                            onOpenSettingsTab: _openSettingsTab,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
        ),
      ),
    );
  }

  // ------------------------------------------------------------ 顶部品牌栏

  Widget _topBar(TdPalette p) {
    return Container(
      height: 48,
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Row(
        children: [
          IconButton(
            tooltip: '菜单',
            onPressed: () => _scaffoldKey.currentState?.openDrawer(),
            icon: Icon(Icons.menu_rounded, color: p.text2),
          ),
          Image.asset('assets/icon_gold.png', width: 26, height: 26),
          const SizedBox(width: 8),
          Text(
            'TailDesk',
            style: TdFont.panelTitle.copyWith(
              color: p.text,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.2,
            ),
          ),
          const Spacer(),
          Material(
            color: p.accentSoft,
            borderRadius: BorderRadius.circular(18),
            child: InkWell(
              key: const ValueKey('taildesk-mobile-scan'),
              borderRadius: BorderRadius.circular(18),
              onTap: _openScanner,
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.qr_code_scanner_rounded,
                        size: 18, color: p.accentInk),
                    const SizedBox(width: 5),
                    Text(
                      '扫一扫',
                      style: TdFont.label.copyWith(
                        color: p.accentInk,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(width: 2),
          AnimatedBuilder(
            animation: TailDeskCloudApi.instance,
            builder: (context, _) {
              final loggedIn = TailDeskCloudApi.instance.isLoggedIn;
              return IconButton(
                tooltip: loggedIn ? '账号' : '登录 / 注册',
                onPressed: () => showAccountDialog(context),
                icon: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Icon(Icons.account_circle_outlined,
                        size: 24, color: p.text2),
                    if (loggedIn)
                      Positioned(
                        right: -1,
                        top: -1,
                        child: Container(
                          width: 9,
                          height: 9,
                          decoration: BoxDecoration(
                            color: p.success,
                            shape: BoxShape.circle,
                            border: Border.all(color: p.surface, width: 1.5),
                          ),
                        ),
                      ),
                  ],
                ),
              );
            },
          ),
        ],
      ),
    );
  }

  // ------------------------------------------------------------ 底部导航

  Widget _bottomBar(TdPalette p) {
    final items = <(IconData, IconData, String)>[
      (Icons.devices_outlined, Icons.devices_rounded, '设备'),
      (Icons.desktop_windows_outlined, Icons.desktop_windows_rounded, '远程控制'),
      (Icons.shield_outlined, Icons.shield_rounded, '本机被控'),
      (Icons.wifi_tethering_outlined, Icons.wifi_tethering_rounded, '附近设备'),
      (Icons.settings_outlined, Icons.settings_rounded, '设置'),
    ];
    final bottomInset = MediaQuery.of(context).padding.bottom;
    return Container(
      padding: EdgeInsets.only(top: 6, bottom: 6 + bottomInset),
      decoration: BoxDecoration(
        color: p.surface,
        border: Border(top: BorderSide(color: p.line)),
      ),
      child: Row(
        children: [
          for (var i = 0; i < items.length; i++)
            if (!isIOS || i != 2) Expanded(child: _bottomItem(p, i, items[i])),
        ],
      ),
    );
  }

  Widget _bottomItem(TdPalette p, int index, (IconData, IconData, String) item) {
    final active = _tab == index;
    return Semantics(
      button: true,
      selected: active,
      label: item.$3,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => _go(index),
        child: AnimatedContainer(
          duration: TdSpace.motion,
          curve: Curves.easeOutCubic,
          margin: const EdgeInsets.symmetric(horizontal: 4),
          padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 2),
          decoration: BoxDecoration(
            color: active ? p.accentSoft : Colors.transparent,
            borderRadius: BorderRadius.circular(11),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(active ? item.$2 : item.$1,
                  size: 22, color: active ? p.accentInk : p.muted),
              const SizedBox(height: 3),
              Text(
                item.$3,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TdFont.small.copyWith(
                  fontSize: 11,
                  color: active ? p.accentInk : p.muted,
                  fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ------------------------------------------------------------ 抽屉（桌面侧栏镜像）

  Widget _drawer(BuildContext context) {
    final p = TdPalette.of(context);
    return Drawer(
      backgroundColor: p.bgApp,
      child: SafeArea(
        child: Builder(
          builder: (drawerContext) {
            void close() => Navigator.of(drawerContext).pop();
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 12, 10),
                  child: Row(
                    children: [
                      Image.asset('assets/icon_gold.png',
                          width: 30, height: 30),
                      const SizedBox(width: 10),
                      Text(
                        'TailDesk',
                        style: TdFont.panelTitle.copyWith(
                          color: p.text,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.2,
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: ListView(
                    padding: EdgeInsets.zero,
                    children: [
                      _drawerGroupLabel('远程协助', p),
                      _drawerItem(
                        p,
                        Icons.desktop_windows_outlined,
                        '远程控制',
                        _tab == 1 && !_detailOpen,
                        () {
                          close();
                          _go(1);
                        },
                      ),
                      _drawerItem(
                        p,
                        Icons.qr_code_scanner_rounded,
                        '扫一扫连接',
                        false,
                        () {
                          close();
                          Future.delayed(
                            const Duration(milliseconds: 180),
                            () {
                              if (mounted) _openScanner();
                            },
                          );
                        },
                      ),
                      _drawerItem(
                        p,
                        Icons.star_border_rounded,
                        '收藏设备',
                        _tab == 0 && _devSeg == 1 && !_detailOpen,
                        () {
                          close();
                          _go(0, seg: 1);
                        },
                      ),
                      const SizedBox(height: 6),
                      if (!isIOS)
                        _drawerItem(
                          p,
                          Icons.shield_outlined,
                          '本机被控',
                          _tab == 2 && !_detailOpen,
                          () {
                            close();
                            _go(2);
                          },
                        ),
                      _drawerItem(
                        p,
                        Icons.wifi_tethering,
                        '附近设备',
                        _tab == 3 && !_detailOpen,
                        () {
                          close();
                          _go(3);
                        },
                      ),
                      const SizedBox(height: 6),
                      _drawerGroupLabel('我的设备', p),
                      AnimatedBuilder(
                        animation: gFFI.recentPeersModel,
                        builder: (context, _) {
                          final peers = gFFI.recentPeersModel.peers
                              .where((e) => e.id.isNotEmpty)
                              .toList();
                          String labelOf(dynamic e) => e.alias.isNotEmpty
                              ? e.alias
                              : (e.hostname.isNotEmpty
                                  ? e.hostname
                                  : formatID(e.id));
                          peers.sort((a, b) {
                            final ao = isPeerOnlineAnywhere(a), bo = isPeerOnlineAnywhere(b);
                            if (ao != bo) return ao ? -1 : 1;
                            return labelOf(a)
                                .toLowerCase()
                                .compareTo(labelOf(b).toLowerCase());
                          });
                          final shown =
                              peers.take(8).toList(growable: false);
                          if (shown.isEmpty) {
                            return Padding(
                              padding:
                                  const EdgeInsets.fromLTRB(24, 6, 12, 8),
                              child: Text(
                                '还没有连接过的设备',
                                style: TdFont.desc.copyWith(
                                    fontSize: 11, color: p.muted),
                              ),
                            );
                          }
                          return Column(
                            children: [
                              for (final peer in shown)
                                _drawerRecentPeer(p, peer, labelOf(peer), () {
                                  close();
                                  _openDetailFromPeer(peer);
                                }),
                            ],
                          );
                        },
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(10, 4, 10, 8),
                        child: _drawerItem(
                          p,
                          Icons.grid_view_rounded,
                          '全部设备',
                          _tab == 0 && _devSeg == 2 && !_detailOpen,
                          () {
                            close();
                            _go(0, seg: 2);
                          },
                        ),
                      ),
                      AnimatedBuilder(
                        animation: TailDeskUpdate.instance,
                        builder: (context, _) {
                          final up = TailDeskUpdate.instance;
                          if (!up.hasUpdate) return const SizedBox.shrink();
                          return Padding(
                            padding: const EdgeInsets.fromLTRB(10, 2, 10, 6),
                            child: InkWell(
                              borderRadius: BorderRadius.circular(9),
                              onTap: () => _launchUpdateUrl(up.downloadUrl!),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 12, vertical: 10),
                                decoration: BoxDecoration(
                                  color: Color.alphaBlend(
                                      p.accentLine, p.surface),
                                  borderRadius: BorderRadius.circular(9),
                                  border: Border.all(color: p.accentLine),
                                ),
                                child: Row(
                                  children: [
                                    Icon(Icons.system_update_alt_rounded,
                                        size: 18, color: p.accentInk),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        '发现新版本 v${up.latestVersion}',
                                        style: TdFont.label.copyWith(
                                            color: p.accentInk,
                                            fontWeight: FontWeight.w600),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
                  child: AnimatedBuilder(
                    animation: TailDeskCloudApi.instance,
                    builder: (context, _) {
                      final api = TailDeskCloudApi.instance;
                      final loggedIn = api.isLoggedIn;
                      final name = api.usernameSync;
                      return Container(
                        decoration: BoxDecoration(
                          color: p.surface,
                          borderRadius:
                              BorderRadius.circular(TdSpace.chipRadius),
                          border: Border.all(color: p.line),
                        ),
                        child: InkWell(
                          borderRadius:
                              BorderRadius.circular(TdSpace.chipRadius),
                          onTap: () {
                            close();
                            Future.delayed(
                              const Duration(milliseconds: 260),
                              () {
                                if (mounted) showAccountDialog(context);
                              },
                            );
                          },
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 12),
                            child: Row(
                              children: [
                                Stack(
                                  clipBehavior: Clip.none,
                                  children: [
                                    Icon(Icons.person_outline_rounded,
                                        size: 20, color: p.text2),
                                    if (loggedIn)
                                      Positioned(
                                        right: -2,
                                        top: -2,
                                        child: Container(
                                          width: 8,
                                          height: 8,
                                          decoration: BoxDecoration(
                                            color: p.success,
                                            shape: BoxShape.circle,
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Text(
                                    loggedIn
                                        ? (name.isEmpty ? '云端账号' : name)
                                        : '登录 / 注册',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TdFont.label.copyWith(
                                      color: p.text,
                                      fontWeight: loggedIn
                                          ? FontWeight.w600
                                          : FontWeight.w500,
                                    ),
                                  ),
                                ),
                                Icon(Icons.chevron_right,
                                    size: 16, color: p.muted),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _drawerGroupLabel(String text, TdPalette p) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 8, 12, 4),
      child: Text(
        text,
        style: TdFont.desc.copyWith(color: p.muted, fontWeight: FontWeight.w600),
      ),
    );
  }

  Widget _drawerItem(
      TdPalette p, IconData icon, String label, bool active, VoidCallback onTap) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 1),
      child: InkWell(
        borderRadius: BorderRadius.circular(9),
        onTap: onTap,
        child: Container(
          height: 42,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: active ? p.accentSoft : Colors.transparent,
            borderRadius: BorderRadius.circular(9),
          ),
          child: Row(
            children: [
              Icon(icon, size: 18, color: active ? p.accentInk : p.text2),
              const SizedBox(width: 12),
              Text(
                label,
                style: TdFont.nav.copyWith(
                  color: active ? p.accentInk : p.text2,
                  fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _drawerRecentPeer(
      TdPalette p, dynamic peer, String name, VoidCallback onTap) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10),
      child: InkWell(
        borderRadius: BorderRadius.circular(9),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          child: Row(
            children: [
              PlatformMark(
                size: 19,
                platform: peer.platform ?? '',
                color: isPeerOnlineAnywhere(peer)
                    ? p.accentInk
                    : p.muted,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TdFont.body.copyWith(color: p.text2),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ------------------------------------------------------------ 设备页

  Widget _devicesTab(TdPalette p) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(32, 4, 32, 4),
          child: TdSegmented<int>(
            expand: true,
            options: const [(0, '最近'), (1, '收藏'), (2, '全部')],
            value: _devSeg,
            onChanged: (v) {
              if (v != _devSeg) setState(() => _devSeg = v);
            },
          ),
        ),
        Expanded(
          child: IndexedStack(
            index: _devSeg,
            sizing: StackFit.expand,
            children: const [
              _MobileRecentDevicesView(),
              FavoritesPage(),
              AllDevicesPage(),
            ],
          ),
        ),
      ],
    );
  }

  // ------------------------------------------------------------ 设备详情

  Widget _detailView(TdPalette p) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          height: 48,
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Row(
            children: [
              IconButton(
                tooltip: '返回',
                onPressed: () => setState(() => _detailOpen = false),
                icon: Icon(Icons.arrow_back_rounded, color: p.text2),
              ),
              const SizedBox(width: 2),
              Text(
                '设备详情',
                style: TdFont.panelTitle.copyWith(color: p.text),
              ),
            ],
          ),
        ),
        Divider(height: 1, thickness: 1, color: p.line),
        const Expanded(child: DeviceDetailPage()),
      ],
    );
  }

  Future<void> _launchUpdateUrl(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null) return;
    try {
      final ok =
          await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!ok && mounted) showToast('无法打开下载链接');
    } catch (_) {
      if (mounted) showToast('无法打开下载链接');
    }
  }
}

/// 最近设备列表（移动版「我的设备」首页）：在线优先，点设备进设备详情。
class _MobileRecentDevicesView extends StatelessWidget {
  const _MobileRecentDevicesView({Key? key}) : super(key: key);

  String _nameOf(dynamic peer) => peer.alias.isNotEmpty
      ? peer.alias
      : (peer.hostname.isNotEmpty ? peer.hostname : formatID(peer.id));

  @override
  Widget build(BuildContext context) {
    final p = TdPalette.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const PageHeader(
          title: '我的设备',
          subtitle: '最近连接过的设备，在线优先',
        ),
        Expanded(
          child: AnimatedBuilder(
            animation: gFFI.recentPeersModel,
            builder: (context, _) {
              final peers = gFFI.recentPeersModel.peers
                  .where((e) => e.id.isNotEmpty)
                  .toList();
              peers.sort((a, b) {
                final ao = isPeerOnlineAnywhere(a), bo = isPeerOnlineAnywhere(b);
                if (ao != bo) return ao ? -1 : 1;
                return _nameOf(a)
                    .toLowerCase()
                    .compareTo(_nameOf(b).toLowerCase());
              });
              if (peers.isEmpty) {
                return const TdEmptyState(
                  icon: Icons.devices_rounded,
                  title: '还没有连接过的设备',
                  hint: '在「远程控制」里连接一台设备，或登录账号后查看云端设备',
                );
              }
              return ListView.builder(
                padding: const EdgeInsets.fromLTRB(
                    TdSpace.page, 12, TdSpace.page, 24),
                itemCount: peers.length,
                itemBuilder: (context, index) {
                  final peer = peers[index];
                  final name = _nameOf(peer);
                  final peerOnline = isPeerOnlineAnywhere(peer);
                  final tags = <(String, int)>[
                    (
                      peerOnline ? '在线' : '离线',
                      peerOnline ? TdTone.online : TdTone.offline
                    ),
                  ];
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: p.surface,
                        borderRadius:
                            BorderRadius.circular(TdSpace.ctrlRadius),
                        border: Border.all(color: p.line),
                      ),
                      child: DeviceListItem(
                        name: name,
                        id: peer.id,
                        // 完整 tailcat 地址太长，移动端列表不显示第二行。
                        showId: false,
                        online: peerOnline,
                        platform: peer.platform,
                        tags: tags,
                        onTap: () {
                          TailDeskDeviceSelection.instance.select(
                            id: peer.id,
                            name: name,
                            platform: peer.platform,
                            online: peerOnline,
                          );
                          final controller =
                              Get.find<TailDeskMainController>();
                          controller.nav.value = 5;
                        },
                      ),
                    ),
                  );
                },
              );
            },
          ),
        ),
      ],
    );
  }
}
