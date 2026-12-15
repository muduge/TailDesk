import 'dart:async';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:taildesk/common.dart';
import 'package:taildesk/consts.dart';
import 'package:taildesk/models/platform_model.dart';
import 'package:taildesk/models/state_model.dart';

import '../../tokens.dart';
import '../../widgets/common.dart';
import 'tab_about.dart';
import 'tab_audio.dart';
import 'tab_connection.dart';
import 'tab_display.dart';
import 'tab_general.dart';
import 'tab_printer.dart';
import 'tab_security.dart';
import 'settings_lock.dart';

/// 7 个二级 tab 的稳定标识。用枚举而不是下标，这样动态隐藏某个 tab
/// 之后不会把内容错配到别的 tab 上。
enum SettingsTabId {
  general,
  connection,
  security,
  display,
  audio,
  printer,
  about,
}

/// 桌面设置页（新 UI 外壳）。
///
/// 这里只做两件事：画 tab 条、把 tab 分发给对应的内容组件。
/// 所有绑定调用（bind.mainGetOption / mainSetOption / ...）都在各 tab
/// 自己的文件里，和旧 `desktop_setting_page.dart` 一一对应，只换了外壳。
class SettingsPage extends StatefulWidget {
  /// 外部切换 tab 的通道（由主界面外壳注入）。设置页也会把用户点选的
  /// tab 写回这个 notifier，保证「高级设置」等入口总能定位到正确的 tab。
  final ValueNotifier<SettingsTabId>? selectedTab;

  const SettingsPage({Key? key, this.selectedTab}) : super(key: key);

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage>
    with WidgetsBindingObserver {
  SettingsTabId _current = SettingsTabId.general;
  final RxBool _block = false.obs;
  final RxBool _canBeBlocked = false.obs;
  Timer? _videoConnTimer;

  /// 第一次进入某个 tab 时才构建，之后缓存复用。这样安全页的"已解锁"
  /// 状态在切走再切回时不会丢 —— 旧实现是靠 AutomaticKeepAliveClientMixin。
  final Map<SettingsTabId, Widget> _built = <SettingsTabId, Widget>{};

  /// 「安全与授权」和「连接」两个 tab 共享的 PIN 解锁闸状态。
  late final ValueNotifier<bool> _lock = createSettingsLock();

  @override
  void initState() {
    super.initState();
    _current = widget.selectedTab?.value ?? SettingsTabId.general;
    widget.selectedTab?.addListener(_onSelectedTabChanged);
    WidgetsBinding.instance.addObserver(this);
    // 旧设置页靠每秒轮询 canBeBlocked + videoConnCount 决定是否遮罩；
    // 新页迁移同样的行为，避免远程会话进行中本地还能操作设置。
    _videoConnTimer = Timer.periodic(const Duration(seconds: 1), (_) async {
      if (!mounted) return;
      final blocked = await canBeBlocked();
      if (!mounted) return;
      _canBeBlocked.value = blocked;
    });
  }

  @override
  void didUpdateWidget(covariant SettingsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selectedTab != widget.selectedTab) {
      oldWidget.selectedTab?.removeListener(_onSelectedTabChanged);
      widget.selectedTab?.addListener(_onSelectedTabChanged);
      final id = widget.selectedTab?.value;
      if (id != null) _current = id;
    }
  }

  void _onSelectedTabChanged() {
    final id = widget.selectedTab?.value;
    if (id == null || id == _current || !mounted) return;
    setState(() => _current = id);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      shouldBeBlocked(_block, canBeBlocked);
    }
  }

  @override
  void dispose() {
    _videoConnTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    widget.selectedTab?.removeListener(_onSelectedTabChanged);
    _lock.dispose();
    super.dispose();
  }

  /// tab 可见性沿用旧 `DesktopSettingPage.tabKeys` 的判定（构建期固定项，
  /// 主要是 hide-*-settings 这类内建开关）。
  List<(SettingsTabId, String)> _visibleTabs() {
    final tabs = <(SettingsTabId, String)>[];
    if (bind.mainGetBuildinOption(key: kOptionHideGeneralSetting) != 'Y') {
      tabs.add((SettingsTabId.general, translate('General')));
    }
    tabs.add((SettingsTabId.connection, translate('Connection')));
    if (!isWeb &&
        !bind.isOutgoingOnly() &&
        !bind.isDisableSettings() &&
        bind.mainGetBuildinOption(key: kOptionHideSecuritySetting) != 'Y') {
      tabs.add((SettingsTabId.security, translate('Security')));
    }
    if (!bind.isIncomingOnly()) {
      tabs.add((SettingsTabId.display, translate('Display')));
    }
    // 旧页里 audio()/record() 都带 !isWeb 判定，没有内容就不必单开一个 tab。
    if (!isWeb) {
      tabs.add((SettingsTabId.audio, translate('Audio Capture')));
    }
    if (isWindows &&
        !bind.isDisableSettings() &&
        bind.mainGetBuildinOption(key: kOptionHideRemotePrinterSetting) != 'Y') {
      tabs.add((SettingsTabId.printer, translate('Printer')));
    }
    tabs.add((SettingsTabId.about, translate('About')));
    return tabs;
  }

  Widget _content(SettingsTabId id) {
    switch (id) {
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
    final tabs = _visibleTabs();
    var index = tabs.indexWhere((t) => t.$1 == _current);
    if (index < 0) index = 0;

    final children = <Widget>[];
    for (final t in tabs) {
      children.add(_built[t.$1] ??= _content(t.$1));
    }

    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
          PageHeader(title: translate('Settings')),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: TdSpace.page),
            child: TdTabs(
              tabs: [for (final t in tabs) t.$2],
              selected: index,
              onSelect: (i) {
                if (i < 0 || i >= tabs.length) return;
                final id = tabs[i].$1;
                setState(() => _current = id);
                widget.selectedTab?.value = id;
              },
            ),
          ),
          Expanded(
            child: IndexedStack(index: index, children: children),
          ),
      ],
    );
    return Obx(() {
      final videoConnBlock =
          _canBeBlocked.value && stateGlobal.videoConnCount > 0;
      return Stack(
        children: [
          buildRemoteBlock(
            block: _block,
            mask: false,
            use: canBeBlocked,
            child: preventMouseKeyBuilder(
              child: content,
              block: videoConnBlock,
            ),
          ),
          if (videoConnBlock)
            Positioned.fill(
              child: Container(color: Colors.black.withOpacity(0.5)),
            ),
        ],
      );
    });
  }
}
