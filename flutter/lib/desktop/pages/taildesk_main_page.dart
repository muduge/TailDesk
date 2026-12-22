import 'dart:io';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:taildesk/common.dart';
import 'package:taildesk/common/device_online.dart';
import 'package:taildesk/common/formatter/id_formatter.dart';
import 'package:taildesk/common/taildesk_share_settings.dart';
import 'package:taildesk/consts.dart';
import 'package:taildesk/desktop/cloud/taildesk_cloud_api.dart';
import 'package:taildesk/desktop/cloud/taildesk_short_id.dart';
import 'package:taildesk/desktop/cloud/taildesk_update.dart';
import 'package:taildesk/desktop/host_only_mode.dart';
import 'package:taildesk/desktop/ui/pages/host/host_page.dart';
import 'package:taildesk/desktop/ui/pages/lan/lan_page.dart';
import 'package:taildesk/desktop/ui/pages/remote/account_dialog.dart';
import 'package:taildesk/desktop/ui/pages/remote/all_devices_page.dart';
import 'package:taildesk/desktop/ui/pages/remote/device_detail_page.dart';
import 'package:taildesk/desktop/ui/pages/remote/device_selection.dart';
import 'package:taildesk/desktop/ui/pages/remote/favorites_page.dart';
import 'package:taildesk/desktop/ui/pages/remote/remote_page.dart';
import 'package:taildesk/desktop/ui/pages/settings/settings_page.dart';
import 'package:taildesk/desktop/ui/tokens.dart';
import 'package:taildesk/models/platform_model.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:window_manager/window_manager.dart';

/// 新外壳的导航控制器：让外部（标签页顶栏设置图标、被控页「高级设置」）
/// 切到指定一级页面，并把设置页定位到指定 tab。
class TailDeskMainController {
  /// 一级导航索引：0 远程控制 / 1 我的设备 / 2 本机被控 / 3 附近设备 / 4 设置。
  final ValueNotifier<int> nav = ValueNotifier<int>(0);

  /// 新设置页当前选中的 tab；设置页会把用户点选的 tab 同步写回这里。
  final ValueNotifier<SettingsTabId> settingsTab =
      ValueNotifier<SettingsTabId>(SettingsTabId.general);

  /// 切到设置页并定位到 [tab]（缺省「安全与授权」）。
  void openSettings([SettingsTabId tab = SettingsTabId.security]) {
    settingsTab.value = tab;
    nav.value = 6;
  }

  void dispose() {
    nav.dispose();
    settingsTab.dispose();
  }
}

/// TailDesk 主界面外壳。
///
/// 只负责两件事：左侧一级导航，和把选中的页面铺开。
/// 四个页面各自管自己的数据与状态，这里不做业务。
///
/// 顺带承担一个历史包袱：旧首页用 GetX 的 `stop-service` 这个 tag
/// 传递服务运行状态，被控页和设置页都还在读它，所以在这里注册一次。
class TailDeskMainPage extends StatefulWidget {
  /// 被控页「高级设置」的跳转动作。由 [DesktopTabPage] 注入。
  ///
  /// 被控页原来直接 import `desktop_setting_page.dart` 做默认实现，和
  /// `desktop_tab_page.dart` 一起构成了循环依赖；现在改成外壳注入，
  /// 页面侧只保留可空参数（null 就不显示入口）。
  final VoidCallback? onOpenSettings;

  /// 被控页「设置固定密码」对话框。同样由 [DesktopTabPage] 注入。
  final TailDeskSetPassword? openSetPassword;

  /// 外部导航控制器。缺省由本页自己创建。
  final TailDeskMainController? controller;

  const TailDeskMainPage({
    Key? key,
    this.onOpenSettings,
    this.openSetPassword,
    this.controller,
  }) : super(key: key);

  @override
  State<TailDeskMainPage> createState() => _TailDeskMainPageState();
}

class _TailDeskMainPageState extends State<TailDeskMainPage>
    with WidgetsBindingObserver {
  late final TailDeskMainController _controller;
  late final bool _ownsController;
  final RxBool _block = false.obs;
  bool _ownsTag = false;

  int get _nav => _controller.nav.value;
  int _hoverNav = -1;
  bool _hoverUpdate = false;

  /// 仅被控便携版：只显示「本机被控」+「设置」，不提供任何主动连接的入口。
  /// 判定见 `desktop/host_only_mode.dart`（exe 名带 `_host`）。
  late final bool _hostOnly = isHostOnlyMode;

  @override
  void initState() {
    super.initState();
    _controller = widget.controller ?? TailDeskMainController();
    _ownsController = widget.controller == null;
    // 仅被控模式启动直接落在「本机被控」页（索引 2），在监听器注册前设好。
    if (_hostOnly) {
      _controller.nav.value = 2;
    }
    _controller.nav.addListener(_onNavChanged);
    WidgetsBinding.instance.addObserver(this);
    _registerServiceState();
    _startHeartbeat();
    // 桌面端启动即尝试领取本机短 ID（未登录 / 无地址 / 云端不可达时静默跳过，
    // 保留本地旧值；登录成功后由 TailDeskShortId 监听云端状态变化自动重试）。
    TailDeskShortId.instance.ensureClaimed();
    // 启动后自动检查一次软件更新（受设置里「启动时检查更新」开关控制）。
    // 仅被控便携版跟着 U 盘走、靠整体替换升级，不做更新检查。
    if (!_hostOnly && mainGetLocalBoolOptionSync(kOptionEnableCheckUpdate)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        TailDeskUpdate.instance.check();
      });
    }
    // 仅被控模式：主界面只有紧凑被控页，窗口固定为原来的小尺寸。
    if (bind.isIncomingOnly()) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !bind.isIncomingOnly()) return;
        windowManager.setSize(getIncomingOnlyHomeSize());
        setResizable(false);
      });
    }
  }

  void _onNavChanged() {
    if (!mounted) return;
    setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      shouldBeBlocked(_block, canBeBlocked);
    }
  }

  /// 「我的设备」在线状态靠心跳：登录后立即发一次，之后每 60 秒一次。
  /// 已登录时 [TailDeskCloudApi.startHeartbeat] 会马上发首包；退出 / 过期
  /// 会自动停，重新登录后再自动恢复。
  void _startHeartbeat() {
    TailDeskCloudApi.instance.startHeartbeat(
      // 云端「我的设备」里存的是连接地址（tailcat 的 tc… 地址），不是旧的
      // RustDesk 数字 ID —— 否则「我的设备」里点连接会被判成「连接地址无效」。
      deviceIdProvider: () async =>
          (await bind.mainGetOption(key: 'tailcat-addr')).trim(),
      nameProvider: () => Platform.localHostname,
      platformProvider: () => Platform.operatingSystem,
    );
  }

  /// 旧 `DesktopHomePage` 会 `Get.put<RxBool>(svcStopped, tag: 'stop-service')`，
  /// 现在首页换成这个外壳，没人注册了，而 host/settings 两页仍按老约定读它。
  /// 这里补上注册，并在 dispose 时只回收自己创建的那个。
  void _registerServiceState() {
    if (Get.isRegistered<RxBool>(tag: 'stop-service')) {
      return;
    }
    Get.put<RxBool>(
      RxBool(bind.mainGetOptionSync(key: 'stop-service') == 'Y'),
      tag: 'stop-service',
    );
    _ownsTag = true;
  }

  @override
  void dispose() {
    TailDeskCloudApi.instance.stopHeartbeat();
    WidgetsBinding.instance.removeObserver(this);
    _controller.nav.removeListener(_onNavChanged);
    if (_ownsController) {
      _controller.dispose();
    }
    if (_ownsTag && Get.isRegistered<RxBool>(tag: 'stop-service')) {
      Get.delete<RxBool>(tag: 'stop-service');
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = TdPalette.of(context);
    final Widget body;
    if (bind.isIncomingOnly()) {
      // 仅被控模式的窗口只有约 291×352，侧栏 + 四页 IndexedStack 放不下。
      // 这里只渲染紧凑的被控页（HostPage.compact），不给侧栏与完整设置。
      body = Container(
        color: p.bgApp,
        child: const HostPage(compact: true),
      );
    } else {
      body = Container(
        color: p.bgApp,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _sidebar(),
            Expanded(
              child: Padding(
                // 顶栏 DesktopTab 高 28，再留 12 → 纸卡顶边距窗口顶 40。
                padding: const EdgeInsets.only(top: 12),
                child: ClipRRect(
                  borderRadius: const BorderRadius.only(
                    topLeft: Radius.circular(TdSpace.sheetRadius),
                  ),
                  child: ColoredBox(
                    color: p.surface,
                    child: _content(),
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    }
    // 恢复旧首页的远程会话输入拦截：本地有人操作时遮罩并拦截输入。
    return buildRemoteBlock(
      block: _block,
      mask: true,
      use: canBeBlocked,
      child: body,
    );
  }

  // -------------------------------------------------------------- 侧栏

  Widget _sidebar() {
    final p = TdPalette.of(context);
    return SizedBox(
      width: TdSpace.sidebarW,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _logo(p),
          if (_hostOnly) ...[
            // 仅被控版：没有「远程控制 / 收藏设备 / 附近设备 / 全部设备 / 设备详情」，
            // 侧栏只留本机被控与设置。
            const _SideGroupLabel('本机被控'),
            _navItem(2, Icons.shield_outlined, '本机被控', p),
          ] else ...[
            const _SideGroupLabel('远程协助'),
            _navItem(0, Icons.desktop_windows_outlined, '远程控制', p),
            _navItem(1, Icons.star_border_rounded, '收藏设备', p),
            const SizedBox(height: 6),
            _navItem(2, Icons.shield_outlined, '本机被控', p),
            _navItem(3, Icons.wifi_tethering, '附近设备', p),
            const SizedBox(height: 10),
            // 「我的设备」分组放在侧栏最下：最近设备（在线优先）+ 全部设备入口。
            Expanded(
              child: AnimatedBuilder(
                animation: gFFI.recentPeersModel,
                builder: (context, _) => _sideDevices(TdPalette.of(context)),
              ),
            ),
          ],
          // 发现新版本时的侧栏提示（点一下直接打开安装包下载）。
          AnimatedBuilder(
            animation: TailDeskUpdate.instance,
            builder: (context, _) => _updateEntry(TdPalette.of(context)),
          ),
          // 云端账号块：未登录是入口，已登录显示用户名并可点击退出。
          AnimatedBuilder(
            animation: TailDeskCloudApi.instance,
            builder: (context, _) => _accountBlock(TdPalette.of(context)),
          ),
          const SizedBox(height: 2),
          _navItem(6, Icons.settings_outlined, '设置', p),
          const SizedBox(height: 16),
        ],
      ),
    );
  }

  /// 侧栏的「我的设备」分组（放在侧栏最下方）：最近连接的设备，在线优先；
  /// 点设备先打开右侧「设备详情」页（不再直接连接）。
  /// 平台用图标表示，在线=金色图标、离线=灰色图标（不写文字状态）。
  Widget _sideDevices(TdPalette p) {
    final peers = gFFI.recentPeersModel.peers
        .where((e) => e.id.isNotEmpty)
        .toList();
    String labelOf(dynamic e) => e.alias.isNotEmpty
        ? e.alias
        : (e.hostname.isNotEmpty ? e.hostname : formatID(e.id));
    peers.sort((a, b) {
      final ao = isPeerOnlineAnywhere(a), bo = isPeerOnlineAnywhere(b);
      if (ao != bo) return ao ? -1 : 1;
      return labelOf(a).toLowerCase().compareTo(labelOf(b).toLowerCase());
    });
    final shown = peers.take(12).toList(growable: false);
    final allActive = _nav == 4;
    final detailActive = _nav == 5;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _SideGroupLabel('我的设备'),
        if (shown.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 6, 12, 4),
            child: Text('还没有连接过的设备',
                style: TdFont.desc.copyWith(fontSize: 11, color: p.muted)),
          )
        else
          Expanded(
            child: ListView.builder(
              padding: EdgeInsets.zero,
              itemCount: shown.length,
              itemBuilder: (context, index) {
                final peer = shown[index];
                final name = labelOf(peer);
                final selected = detailActive &&
                    TailDeskDeviceSelection.instance.id == peer.id;
                return MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () {
                      TailDeskDeviceSelection.instance.select(
                        id: peer.id,
                        name: name,
                        platform: peer.platform,
                        online: isPeerOnlineAnywhere(peer),
                      );
                      _controller.nav.value = 5;
                    },
                    child: Container(
                      margin: const EdgeInsets.symmetric(horizontal: 10),
                      padding: const EdgeInsets.fromLTRB(12, 7, 10, 7),
                      decoration: BoxDecoration(
                        color: selected ? p.accentSoft : Colors.transparent,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Row(
                        children: [
                          PlatformMark(
                            platform: peer.platform,
                            size: 19,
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
                              style: TdFont.nav.copyWith(
                                  fontSize: 13,
                                  color: selected ? p.accentInk : p.text),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        // 分组最下面的「全部设备」：打开右侧的全部设备页。
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => _controller.nav.value = 4,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: allActive ? p.accentSoft : Colors.transparent,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  children: [
                    Icon(Icons.grid_view_rounded,
                        size: 18, color: allActive ? p.accentInk : p.text2),
                    const SizedBox(width: 10),
                    Text(
                      '全部设备',
                      style: TdFont.nav.copyWith(
                        fontSize: 13.5,
                        color: allActive ? p.accentInk : p.text2,
                        fontWeight:
                            allActive ? FontWeight.w600 : FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _updateEntry(TdPalette p) {
    final up = TailDeskUpdate.instance;
    // 仅被控便携版不提供更新入口（整体替换文件夹升级）。
    if (_hostOnly || !up.hasUpdate) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) {
          if (!_hoverUpdate) setState(() => _hoverUpdate = true);
        },
        onExit: (_) {
          if (_hoverUpdate) setState(() => _hoverUpdate = false);
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => launchUrl(Uri.parse(up.downloadUrl!),
              mode: LaunchMode.externalApplication),
          child: Tooltip(
            message: '发现新版本，点击下载安装包',
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              decoration: BoxDecoration(
                color: _hoverUpdate
                    ? Color.alphaBlend(p.accentLine, p.surface)
                    : p.accentSoft,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: p.accentLine),
              ),
              child: Row(
                children: [
                  Icon(Icons.system_update_alt_rounded,
                      size: 16, color: p.accentInk),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '发现新版本 v${up.latestVersion}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TdFont.label.copyWith(
                          color: p.accentInk,
                          fontWeight: FontWeight.w600,
                          fontSize: 13),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _accountBlock(TdPalette p) {
    final api = TailDeskCloudApi.instance;
    final loggedIn = api.isLoggedIn;
    final name = api.usernameSync;
    final label = loggedIn
        ? (name.isEmpty ? '云端账号' : name)
        : '登录 / 注册';
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
      child: Tooltip(
        message: loggedIn ? '账号与双因素认证' : '登录 / 注册云端账号',
        child: Container(
          decoration: BoxDecoration(
            color: p.surface,
            borderRadius: BorderRadius.circular(TdSpace.chipRadius),
            border: Border.all(color: p.line),
            // 全界唯一允许的白色浮标卡阴影。
            boxShadow: const [
              BoxShadow(
                color: Color(0x0D0F172A),
                blurRadius: 8,
                offset: Offset(0, 2),
              ),
            ],
          ),
          child: Material(
            color: Colors.transparent,
            borderRadius: BorderRadius.circular(TdSpace.chipRadius),
            child: InkWell(
              focusColor: Colors.transparent,
              borderRadius: BorderRadius.circular(TdSpace.chipRadius),
              splashFactory: NoSplash.splashFactory,
              highlightColor: Colors.transparent,
              hoverColor: p.hover,
              // 已登录也进账号对话框（里面再退出登录），避免误触直接掉线。
              onTap: () => showAccountDialog(context),
              child: Container(
                height: TdSpace.navH,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Row(
                  children: [
                    if (loggedIn)
                      Container(
                        width: 7,
                        height: 7,
                        decoration: BoxDecoration(
                          color: p.success,
                          shape: BoxShape.circle,
                        ),
                      )
                    else
                      Icon(Icons.cloud_outlined, size: 17, color: p.muted),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TdFont.nav.copyWith(
                          color: loggedIn ? p.text : p.text2,
                          fontWeight:
                              loggedIn ? FontWeight.w600 : FontWeight.w500,
                        ),
                      ),
                    ),
                    if (loggedIn)
                      Icon(Icons.chevron_right, size: 16, color: p.muted),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _logo(TdPalette p) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 10, 20, 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Image.asset('assets/icon_gold.png', width: 30, height: 30),
              const SizedBox(width: 10),
              Text(
                'TailDesk',
                style: TdFont.panelTitle.copyWith(
                  color: p.text,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.2,
                ),
              ),
            ],
          ),
          // 仅被控版的标识，让人一眼看出这是「只被控」的产物。
          if (_hostOnly) ...[
            const SizedBox(height: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: p.accentSoft,
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                '仅被控模式',
                style: TdFont.pill.copyWith(color: p.accentInk),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _navItem(int index, IconData icon, String label, TdPalette p) {
    final active = _nav == index;
    final hovered = _hoverNav == index;
    // 不用 Material/InkWell：点击后 Material 的焦点/高亮覆层会把整块压成黑底。
    // 这里自己用 MouseRegion + GestureDetector，hover/active 只靠底色。
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) {
          if (_hoverNav != index) setState(() => _hoverNav = index);
        },
        onExit: (_) {
          if (_hoverNav == index) setState(() => _hoverNav = -1);
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => _controller.nav.value = index,
          child: AnimatedContainer(
            duration: TdSpace.motion,
            curve: Curves.easeOutCubic,
            height: TdSpace.navH,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: BoxDecoration(
              color: active
                  ? p.accentSoft
                  : (hovered ? p.hover : Colors.transparent),
              borderRadius: BorderRadius.circular(9),
            ),
            child: Row(
              children: [
                Icon(icon,
                    size: 18, color: active ? p.accentInk : p.text2),
                const SizedBox(width: 12),
                Text(
                  label,
                  style: TdFont.nav.copyWith(
                    fontFamily: isWindows ? 'Microsoft YaHei UI' : null,
                    color: active ? p.accentInk : p.text2,
                    fontWeight: isWindows
                        ? (active ? FontWeight.w700 : FontWeight.w400)
                        : (active ? FontWeight.w600 : FontWeight.w500),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // -------------------------------------------------------------- 内容

  Widget _content() {
    // IndexedStack 让各页面的状态在切换时保留（滚动位置、输入框内容、
    // 安全页的解锁态），代价是同时构建。设置页有惰性构建，可以接受。
    final pages = <Widget>[
      const RemotePage(),
      const FavoritesPage(),
      // 被控页的两个上层入口在这里透传下去，页面本身不再 import 这两个实现。
      HostPage(
        onOpenSettings: widget.onOpenSettings,
        openSetPassword: widget.openSetPassword,
      ),
      const LanPage(),
      const AllDevicesPage(),
      const DeviceDetailPage(),
      SettingsPage(selectedTab: _controller.settingsTab),
    ];
    // 仅被控模式：索引位保持不变（本机被控=2、设置=6），其余位置放空占位，
    // 既不初始化那些页面，也不怕任何残留的导航调用把索引指过去。
    if (_hostOnly) {
      for (var i = 0; i < pages.length; i++) {
        if (i != 2 && i != 6) pages[i] = const SizedBox.shrink();
      }
    }
    return IndexedStack(
      index: _nav,
      sizing: StackFit.expand,
      children: pages,
    );
  }
}

class _SideGroupLabel extends StatelessWidget {
  final String text;
  const _SideGroupLabel(this.text);
  @override
  Widget build(BuildContext context) {
    final p = TdPalette.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 6, 12, 4),
      child: Text(
        text,
        style: TdFont.desc.copyWith(color: p.muted, fontWeight: FontWeight.w600),
      ),
    );
  }
}
