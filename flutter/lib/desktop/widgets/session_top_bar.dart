import 'dart:async';
import 'dart:ui' as ui;

import 'package:bot_toast/bot_toast.dart';
import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:taildesk/common.dart';
import 'package:taildesk/common/shared_state.dart';
import 'package:taildesk/common/widgets/session_control_center.dart';
import 'package:taildesk/common/widgets/session_ui.dart';
import 'package:taildesk/consts.dart';
import 'package:taildesk/desktop/pages/remote_page.dart';
import 'package:taildesk/desktop/widgets/tabbar_widget.dart';
import 'package:taildesk/main.dart';
import 'package:taildesk/models/model.dart';
import 'package:taildesk/models/platform_model.dart';
import 'package:taildesk/models/state_model.dart';

/// 会话窗口顶部一体化栏（36px）。
///
/// 一条栏内：品牌小图标 → 会话挂标（可多个，点开=切换显示器）→ ＋ →
/// 弹性空白 → 信号格 → 等宽计时 → 麦克风 → 控制中心（金色胶囊）→
/// 最小化/最大化/关闭。整条可拖动移动窗口，双击最大化。
///
/// 取代旧的「标签栏 + 浮动工具条」两层 chrome；所有菜单入口都在控制中心浮层里。
class SessionTopBar extends StatefulWidget {
  final DesktopTabController controller;
  final Future<bool> Function()? onWindowCloseButton;
  final Widget Function(String key, CancelFunc cancelFunc)? tabMenuBuilder;
  final VoidCallback onOpenControlCenter;
  final bool controlCenterOpen;
  final bool collapsed;

  const SessionTopBar({
    Key? key,
    required this.controller,
    required this.onOpenControlCenter,
    this.onWindowCloseButton,
    this.tabMenuBuilder,
    this.controlCenterOpen = false,
    this.collapsed = false,
  }) : super(key: key);

  @override
  State<SessionTopBar> createState() => _SessionTopBarState();
}

class _SessionTopBarState extends State<SessionTopBar> {
  final Stopwatch _stopwatch = Stopwatch()..start();
  Timer? _ticker;
  bool _fsHover = false;
  bool _collapsed = false;
  int _lastClickTime = 0;

  DesktopTabController get controller => widget.controller;
  DesktopTabState get state => controller.state.value;

  @override
  void initState() {
    super.initState();
    _collapsed = widget.collapsed;
    // The tab body (and with it the RemotePage's FFI) is mounted after the
    // window chrome in the first frame. Rebuild once after that frame so the
    // status/mic/monitor widgets have the session state available.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() {});
    });
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void didUpdateWidget(covariant SessionTopBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 两个方向都要跟：控制中心「折叠顶部栏」打开时传进来的是 collapsed: true，
    // 只处理 false 的话点了没反应。
    if (oldWidget.collapsed != widget.collapsed) {
      _collapsed = widget.collapsed;
    }
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  RemotePage? get _selectedPage {
    final tabs = state.tabs;
    if (tabs.isEmpty) return null;
    final i = state.selected;
    if (i < 0 || i >= tabs.length) return null;
    final page = tabs[i].page;
    return page is RemotePage ? page : null;
  }

  RemotePage? _pageOf(String key) {
    for (final t in state.tabs) {
      if (t.key == key) {
        final page = t.page;
        return page is RemotePage ? page : null;
      }
    }
    return null;
  }

  void _toggleCollapsed(bool v) {
    setState(() => _collapsed = v);
  }

  Future<void> _toggleMaximize() async {
    final maximize = await toggleMaximize(false);
    stateGlobal.setMaximized(maximize);
  }

  Future<void> _closeWindow() async {
    final ok = await widget.onWindowCloseButton?.call() ?? true;
    if (!ok) return;
    Future.delayed(Duration.zero, () async {
      try {
        await WindowController.fromWindowId(kWindowId!).close();
      } catch (e) {
        debugPrint('close session window failed: $e');
      }
    });
  }

  Future<void> _minimize() async {
    try {
      await WindowController.fromWindowId(kWindowId!).minimize();
    } catch (e) {
      debugPrint('minimize session window failed: $e');
    }
  }

  void _selectTab(String key) {
    controller.jumpToByKey(key);
  }

  void _openDisplayMenu(String key, RemotePage page, Offset? position) {
    final ffi = page.ffiOrNull;
    if (ffi == null) return;
    final pi = ffi.ffiModel.pi;
    if (pi.displays.length < 2) return;
    final cur = CurrentDisplayState.find(key).value;
    showRightMenu(
      (CancelFunc cancelFunc) {
        return _DisplayMenu(
          displays: pi.displays,
          current: cur,
          onSelected: (i) {
            cancelFunc();
            final individual = bind.sessionGetDisplaysAsIndividualWindows(
                    sessionId: ffi.sessionId) ==
                'Y';
            if (individual && i >= 0) {
              openMonitorInNewTabOrWindow(i, key, pi);
            } else {
              openMonitorInTheSameTab(i, ffi, pi);
            }
          },
        );
      },
      target: position,
    );
  }

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final fullscreen = stateGlobal.fullscreen.value;
      final bar = Container(
        height: kSessionTopBarHeight,
        decoration: const BoxDecoration(
          color: SessionColors.bar,
          border: Border(bottom: BorderSide(color: Color(0x0FFFFFFF))),
        ),
        child: _collapsed ? _buildCollapsed(context) : _buildBar(context),
      );
      if (!fullscreen) return bar;
      // 全屏：鼠标移到屏幕顶部再淡出显示。
      return MouseRegion(
        onEnter: (_) => setState(() => _fsHover = true),
        onExit: (_) => setState(() => _fsHover = false),
        child: AnimatedOpacity(
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOut,
          opacity: _fsHover ? 1 : 0,
          child: bar,
        ),
      );
    });
  }

  /// 折叠态：只留一个小圆点胶囊（kOptionCollapseToolbar 的会话内形态）。
  Widget _buildCollapsed(BuildContext context) {
    return Align(
      alignment: Alignment.centerLeft,
      child: Padding(
        padding: const EdgeInsets.only(left: 8),
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) => _toggleCollapsed(false),
          child: GestureDetector(
            onTap: () => _toggleCollapsed(false),
            child: Container(
              height: 14,
              padding: const EdgeInsets.symmetric(horizontal: 6),
              decoration: BoxDecoration(
                color: SessionColors.accentSoft,
                borderRadius: BorderRadius.circular(7),
                border: Border.all(color: const Color(0x47EFB348)),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 5,
                    height: 5,
                    decoration: const BoxDecoration(
                      color: SessionColors.accent,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 4),
                  const Icon(Icons.expand_more,
                      size: 10, color: SessionColors.accent),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBar(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onPanStart: (_) => startDragging(false),
      onPanCancel: () => setMovable(false, false),
      onPanEnd: (_) => setMovable(false, false),
      onTap: () {
        final now = DateTime.now().millisecondsSinceEpoch;
        final elapsed = now - _lastClickTime;
        _lastClickTime = now;
        if (elapsed < bind.getDoubleClickTime()) {
          _toggleMaximize();
        }
      },
      child: LayoutBuilder(builder: (context, constraints) {
        final showBrand = constraints.maxWidth > 620;
        final showLabel = constraints.maxWidth > 780;
        return Row(
          children: [
            const SizedBox(width: 10),
            if (showBrand) ...[
              loadIcon(16),
              const SizedBox(width: 7),
              const Text('TailDesk',
                  style: TextStyle(
                      fontSize: 12, color: Color(0x80FFFFFF))),
              const SizedBox(width: 7),
            ],
            Expanded(child: _buildTabs(context)),
            const SizedBox(width: 4),
            const AddButton(),
            const SizedBox(width: 4),
            _buildStatus(context),
            const SizedBox(width: 6),
            _buildTimer(),
            const SizedBox(width: 4),
            _buildMic(context),
            const SizedBox(width: 6),
            _buildControlCenterButton(context, showLabel),
            const SizedBox(width: 2),
            if (!kUseCompatibleUiMode && !isMacOS) ...[
              Container(
                width: 1,
                height: 16,
                margin: const EdgeInsets.symmetric(horizontal: 4),
                color: const Color(0x1AFFFFFF),
              ),
              SessionBarIconButton(
                icon: Icons.remove,
                tooltip: translate('Minimize'),
                onTap: _minimize,
              ),
              SessionBarIconButton(
                icon: stateGlobal.isMaximized.isTrue
                    ? Icons.filter_none
                    : Icons.crop_square,
                tooltip: stateGlobal.isMaximized.isTrue
                    ? translate('Restore')
                    : translate('Maximize'),
                onTap: _toggleMaximize,
              ),
              SessionBarIconButton(
                icon: Icons.close,
                tooltip: translate('Close'),
                onTap: _closeWindow,
              ),
            ],
            const SizedBox(width: 4),
          ],
        );
      }),
    );
  }

  Widget _buildTabs(BuildContext context) {
    final tabs = state.tabs;
    if (tabs.isEmpty) return const SizedBox.shrink();
    return ListView.separated(
      scrollDirection: Axis.horizontal,
      itemCount: tabs.length,
      separatorBuilder: (_, __) => const SizedBox(width: 6),
      itemBuilder: (context, i) {
        final tab = tabs[i];
        final selected = i == state.selected;
        return _SessionChip(
          key: ValueKey('session-chip-${tab.key}'),
          label: getDesktopTabLabel(
              tab.key, bind.mainGetPeerOptionSync(id: tab.key, key: 'alias')),
          monitor: _monitorLabel(tab.key),
          selected: selected,
          badge: unreadMessageCountBuilder(
              UnreadChatCountState.find(tab.key)),
          onTap: (position) {
            _selectTab(tab.key);
            final page = _pageOf(tab.key);
            if (page != null) _openDisplayMenu(tab.key, page, position);
          },
          onClose: tab.closable ? tab.onTabCloseButton : null,
          onContextMenu: (position) {
            final builder = widget.tabMenuBuilder;
            if (builder == null) return;
            showRightMenu(
              (cancelFunc) => builder(tab.key, cancelFunc),
              target: position,
            );
          },
        );
      },
    );
  }

  String? _monitorLabel(String key) {
    final page = _pageOf(key);
    final ffi = page?.ffiOrNull;
    if (page == null || ffi == null) return null;
    final pi = ffi.ffiModel.pi;
    if (!pi.isSet.isTrue || pi.displays.length < 2) return null;
    final cur = CurrentDisplayState.find(key).value;
    if (cur == kAllDisplayValue) return '全部';
    if (cur >= 0) return '显示器 ${cur + 1}';
    return null;
  }

  Widget _buildStatus(BuildContext context) {
    final page = _selectedPage;
    final ffi = page?.ffiOrNull;
    if (page == null || ffi == null) return const SizedBox.shrink();
    final conn = ConnectionTypeState.find(page.id);
    return Obx(() {
      final delay = _delayOf(ffi);
      final stream = conn.stream_type.value;
      final pathLabel = tailDeskConnectionLabel(stream);
      final path = pathLabel == null ? '—' : translate(pathLabel);
      final res = _resolutionOf(ffi);
      final tip = '$path · ${delay == null ? '—' : '${delay}ms'} · $res';
      return Tooltip(
        message: tip,
        waitDuration: const Duration(milliseconds: 400),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SessionSignalBars(delayMs: delay),
              const SizedBox(width: 6),
            ],
          ),
        ),
      );
    });
  }

  int? _delayOf(FFI ffi) {
    final raw = ffi.qualityMonitorModel.data.delay;
    if (raw == null) return null;
    final m = RegExp(r'[0-9]+(?:\.[0-9]+)?').firstMatch(raw);
    if (m == null) return null;
    return double.tryParse(m.group(0)!)?.round();
  }

  String _resolutionOf(FFI ffi) {
    final pi = ffi.ffiModel.pi;
    final cur = pi.currentDisplay;
    if (cur == kAllDisplayValue) return '多屏';
    if (cur >= 0 && cur < pi.displays.length) {
      return '${pi.displays[cur].width}x${pi.displays[cur].height}';
    }
    return '—';
  }

  Widget _buildTimer() {
    return Text(
      formatSessionElapsed(_stopwatch.elapsed),
      style: sessionMono(12, color: const Color(0xB8FFFFFF)),
    );
  }

  Widget _buildMic(BuildContext context) {
    final page = _selectedPage;
    final ffi = page?.ffiOrNull;
    if (page == null || ffi == null) return const SizedBox.shrink();
    final muted = bind.sessionGetToggleOptionSync(
        sessionId: ffi.sessionId, arg: 'disable-audio');
    return SessionBarIconButton(
      icon: muted ? Icons.mic_off : Icons.mic_none,
      tooltip: muted ? '取消静音' : '静音',
      active: muted,
      onTap: () async {
        await bind.sessionToggleOption(
            sessionId: ffi.sessionId, value: 'disable-audio');
        if (mounted) setState(() {});
      },
    );
  }

  Widget _buildControlCenterButton(BuildContext context, bool showLabel) {
    final active = widget.controlCenterOpen;
    return _ControlCenterButton(
      label: showLabel ? '控制中心' : null,
      active: active,
      onTap: widget.onOpenControlCenter,
    );
  }
}

class _ControlCenterButton extends StatefulWidget {
  final String? label;
  final bool active;
  final VoidCallback onTap;

  const _ControlCenterButton({
    Key? key,
    this.label,
    required this.active,
    required this.onTap,
  }) : super(key: key);

  @override
  State<_ControlCenterButton> createState() => _ControlCenterButtonState();
}

class _ControlCenterButtonState extends State<_ControlCenterButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final active = widget.active;
    return Tooltip(
      message: '控制中心 (Ctrl+Alt+Shift+C)',
      waitDuration: const Duration(milliseconds: 500),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            height: 26,
            padding: EdgeInsets.symmetric(horizontal: widget.label == null ? 6 : 9),
            decoration: BoxDecoration(
              color: active || _hover
                  ? SessionColors.accentStrong
                  : SessionColors.accentSoft,
              borderRadius: BorderRadius.circular(7),
              border: Border.all(
                color: active || _hover
                    ? const Color(0x8CEFB348)
                    : const Color(0x47EFB348),
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.settings, size: 13, color: SessionColors.accent),
                if (widget.label != null) ...[
                  const SizedBox(width: 6),
                  Text(widget.label!,
                      style: const TextStyle(
                          fontSize: 12, color: SessionColors.accent)),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SessionChip extends StatefulWidget {
  final String label;
  final String? monitor;
  final bool selected;
  final Widget? badge;
  final void Function(Offset? position) onTap;
  final VoidCallback? onClose;
  final void Function(Offset position) onContextMenu;

  const _SessionChip({
    Key? key,
    required this.label,
    this.monitor,
    required this.selected,
    this.badge,
    required this.onTap,
    this.onClose,
    required this.onContextMenu,
  }) : super(key: key);

  @override
  State<_SessionChip> createState() => _SessionChipState();
}

class _SessionChipState extends State<_SessionChip> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final bg = widget.selected
        ? const Color(0x1FFFFFFF)
        : (_hover ? const Color(0x14FFFFFF) : const Color(0x0FFFFFFF));
    return Listener(
      onPointerDown: (e) {
        if (e.kind == ui.PointerDeviceKind.mouse && e.buttons == 2) {
          widget.onContextMenu(e.position);
        }
      },
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          onTapUp: (d) => widget.onTap(d.globalPosition),
          child: Container(
            height: 26,
            padding: EdgeInsets.only(
                left: 9, right: widget.onClose != null ? 4 : 10),
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: widget.selected
                    ? const Color(0x2EFFFFFF)
                    : const Color(0x1AFFFFFF),
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.desktop_windows_outlined,
                    size: 13, color: Color(0x99FFFFFF)),
                const SizedBox(width: 6),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 190),
                child: Text(
                  widget.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontSize: 12, color: Color(0xEBFFFFFF)),
                ),
              ),
                if (widget.monitor != null) ...[
                  const SizedBox(width: 4),
                  Text(
                    '· ${widget.monitor}',
                    style: const TextStyle(
                        fontSize: 11, color: Color(0x99FFFFFF)),
                  ),
                ],
                if (widget.badge != null) ...[
                  const SizedBox(width: 4),
                  widget.badge!,
                ],
                if (widget.onClose != null) ...[
                  const SizedBox(width: 4),
                  GestureDetector(
                    onTap: widget.onClose,
                    child: Container(
                      width: 16,
                      height: 16,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: _hover ? const Color(0x14FFFFFF) : Colors.transparent,
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: const Icon(Icons.close,
                          size: 11, color: Color(0x8CFFFFFF)),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 会话挂标点开的显示器菜单（深色，与顶栏一致）。
class _DisplayMenu extends StatelessWidget {
  final List<Display> displays;
  final int current;
  final ValueChanged<int> onSelected;

  const _DisplayMenu({
    Key? key,
    required this.displays,
    required this.current,
    required this.onSelected,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: Container(
        width: 200,
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
        decoration: BoxDecoration(
          color: SessionColors.panel,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: const Color(0x1FFFFFFF)),
          boxShadow: const [
            BoxShadow(
              color: Color(0x8C000000),
              blurRadius: 24,
              offset: Offset(0, 10),
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < displays.length; i++)
              _menuRow(
                label: '显示器 ${i + 1}',
                trailing: '${displays[i].width}×${displays[i].height}',
                selected: current == i,
                onTap: () => onSelected(i),
              ),
            if (displays.length > 1)
              _menuRow(
                label: '全部显示器',
                selected: current == kAllDisplayValue,
                onTap: () => onSelected(kAllDisplayValue),
              ),
          ],
        ),
      ),
    );
  }

  Widget _menuRow({
    required String label,
    String? trailing,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      child: Container(
        height: 30,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Row(
          children: [
            Expanded(
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  color: selected ? SessionColors.accent : SessionColors.text,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                ),
              ),
            ),
            if (trailing != null)
              Text(trailing,
                  style: sessionMono(10, color: SessionColors.textFaint)),
          ],
        ),
      ),
    );
  }
}
