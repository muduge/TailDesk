import 'dart:convert';
import 'dart:async';
import 'dart:ui' as ui;

import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:taildesk/common.dart';
import 'package:taildesk/common/shared_state.dart';
import 'package:taildesk/common/widgets/session_control_center.dart';
import 'package:taildesk/common/widgets/toolbar.dart';
import 'package:taildesk/consts.dart';
import 'package:taildesk/models/input_model.dart';
import 'package:taildesk/models/state_model.dart';
import 'package:taildesk/desktop/pages/remote_page.dart';
import 'package:taildesk/desktop/ui/tokens.dart';
import 'package:taildesk/desktop/widgets/remote_toolbar.dart';
import 'package:taildesk/desktop/widgets/session_top_bar.dart';
import 'package:taildesk/desktop/widgets/tabbar_widget.dart';
import 'package:taildesk/desktop/widgets/material_mod_popup_menu.dart'
    as mod_menu;
import 'package:taildesk/desktop/widgets/popup_menu.dart';
import 'package:taildesk/utils/multi_window_manager.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:get/get.dart';
import 'package:bot_toast/bot_toast.dart';

import '../../common/widgets/dialog.dart';
import '../../models/platform_model.dart';

class _MenuTheme {
  // 会话窗口统一 TailDesk 金（旧名 blueColor 保留，语义=强调色）。
  static const Color blueColor = Color(0xFFEFB348);
  // kMinInteractiveDimension
  static const double height = 20.0;
  static const double dividerHeight = 12.0;
}

class ConnectionTabPage extends StatefulWidget {
  final Map<String, dynamic> params;

  const ConnectionTabPage({Key? key, required this.params}) : super(key: key);

  @override
  State<ConnectionTabPage> createState() => _ConnectionTabPageState(params);
}

class _ConnectionTabPageState extends State<ConnectionTabPage> {
  final tabController =
      Get.put(DesktopTabController(tabType: DesktopTabType.remoteScreen));
  final contentKey = UniqueKey();
  static const IconData selectedIcon = Icons.desktop_windows_sharp;
  static const IconData unselectedIcon = Icons.desktop_windows_outlined;
  // 会话窗口标签页左上角的小图标：用 TailDesk 菱形品牌图（assets/icon.png）。
  // 标签栏左侧已经显示品牌 logo（loadIcon(16)），每个标签再画一次品牌图标
  // 会出现「两个一样的菱形」，所以标签内不再显示图标。
  static Widget tabIcon() => const SizedBox.shrink();

  String? peerId;
  bool _isScreenRectSet = false;
  int? _display;

  // ---- 顶部一体化栏 + 控制中心浮层（会话窗口 chrome）----
  final Stopwatch _sessionStopwatch = Stopwatch();
  bool _ccOpen = false;
  bool _barCollapsed = false;
  bool _legacyToolbarVisible = false;
  SessionControlGroup _ccGroup = SessionControlGroup.screen;

  var connectionMap = RxList<Widget>.empty(growable: true);

  _ConnectionTabPageState(Map<String, dynamic> params) {
    RemoteCountState.init();
    peerId = params['id'];
    final sessionId = params['session_id'];
    final tabWindowId = params['tab_window_id'];
    final display = params['display'];
    final displays = params['displays'];
    final screenRect = parseParamScreenRect(params);
    _isScreenRectSet = screenRect != null;
    _display = display as int?;
    tryMoveToScreenAndSetFullscreen(screenRect);
    if (peerId != null) {
      ConnectionTypeState.init(peerId!);
      tabController.onSelected = (id) {
        final remotePage = tabController.widget(id);
        if (remotePage is RemotePage) {
          final ffi = remotePage.ffi;
          bind.setCurSessionId(sessionId: ffi.sessionId);
        }
        WindowController.fromWindowId(params['windowId'])
            .setTitle(getWindowNameWithId(id));
        UnreadChatCountState.find(id).value = 0;
      };
      tabController.add(TabInfo(
        key: peerId!,
        label: peerId!,
        selectedIcon: selectedIcon,
        unselectedIcon: unselectedIcon,
        iconWidget: tabIcon(),
        onTabCloseButton: () async {
          if (await desktopTryShowTabAuditDialogCloseCancelled(
            id: peerId!,
            tabController: tabController,
          )) {
            return;
          }
          tabController.closeBy(peerId!);
        },
        page: RemotePage(
          key: ValueKey(peerId),
          id: peerId!,
          sessionId: sessionId == null ? null : SessionID(sessionId),
          tabWindowId: tabWindowId,
          display: display,
          displays: displays?.cast<int>(),
          password: params['password'],
          toolbarState: ToolbarState(),
          tabController: tabController,
          switchUuid: params['switch_uuid'],
          forceRelay: params['forceRelay'],
          isSharedPassword: params['isSharedPassword'],
          viewOnly: params['viewOnly'] == true,
        ),
      ));
      _update_remote_count();
    }
    tabController.onRemoved = (_, id) => onRemoveId(id);
    rustDeskWinManager.setMethodHandler(_remoteMethodHandler);
  }

  @override
  void initState() {
    super.initState();
    _sessionStopwatch.start();
    HardwareKeyboard.instance.addHandler(_handleSessionKeyEvent);
    WidgetsBinding.instance.addPostFrameCallback((_) => _initSessionChrome());

    if (!_isScreenRectSet) {
      Future.delayed(Duration.zero, () {
        restoreWindowPosition(
          WindowType.RemoteDesktop,
          windowId: windowId(),
          peerId: tabController.state.value.tabs.isEmpty
              ? null
              : tabController.state.value.tabs[0].key,
          display: _display,
        );
      });
    }
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_handleSessionKeyEvent);
    _sessionStopwatch.stop();
    super.dispose();
  }

  /// 读取本窗口会话的 chrome 状态：经典工具栏是否显示、顶部栏是否折叠。
  Future<void> _initSessionChrome() async {
    _legacyToolbarVisible = loadLegacyToolbarVisible();
    stateGlobal.setLegacyToolbar(_legacyToolbarVisible);
    final page = _selectedRemotePage;
    final ffi = page?.ffiOrNull;
    if (page != null && ffi != null) {
      // 旧浮动工具条不再常驻渲染，这里补一次工具动作注册，保证
      // Ctrl+Alt+Del / 截图 / 重启等会话快捷键在连接后立刻可用。
      try {
        toolbarControls(context, page.id, ffi);
      } catch (e) {
        debugPrint('register session toolbar actions failed: $e');
      }
      final collapse = await bind.sessionGetToggleOption(
          sessionId: ffi.sessionId, arg: kOptionCollapseToolbar);
      if (mounted && collapse != null && collapse != _barCollapsed) {
        setState(() => _barCollapsed = collapse);
      }
    }
    final group = loadLastGroup();
    if (mounted && group != _ccGroup) setState(() => _ccGroup = group);
  }

  RemotePage? get _selectedRemotePage {
    final tabs = tabController.state.value.tabs;
    final i = tabController.state.value.selected;
    if (i < 0 || i >= tabs.length) return null;
    final page = tabs[i].page;
    return page is RemotePage ? page : null;
  }

  void _toggleControlCenter() {
    setState(() {
      _ccOpen = !_ccOpen;
      if (_ccOpen) _ccGroup = loadLastGroup();
    });
  }

  void _closeControlCenter() {
    if (_ccOpen) setState(() => _ccOpen = false);
  }

  /// Ctrl+Alt+Shift+C 开关控制中心；Esc 关闭（先于远端按键转发）。
  bool _handleSessionKeyEvent(KeyEvent event) {
    if (event is KeyUpEvent) return false;
    final hk = HardwareKeyboard.instance;
    final ctrl = hk.isControlPressed;
    final alt = hk.isAltPressed;
    final shift = hk.isShiftPressed;
    if (ctrl && alt && shift && event.logicalKey == LogicalKeyboardKey.keyC) {
      _toggleControlCenter();
      return true;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape && _ccOpen) {
      _closeControlCenter();
      return true;
    }
    return false;
  }

  void _setBarCollapsed(bool v) {
    final page = _selectedRemotePage;
    setState(() => _barCollapsed = v);
    if (page != null) {
      bind.sessionToggleOption(
          sessionId: page.ffi.sessionId, value: kOptionCollapseToolbar);
    }
  }

  void _toggleLegacyToolbar() {
    setState(() {
      _legacyToolbarVisible = !_legacyToolbarVisible;
      stateGlobal.setLegacyToolbar(_legacyToolbarVisible);
      saveLegacyToolbarVisible(_legacyToolbarVisible);
    });
  }

  void _disconnectSelected() {
    _closeControlCenter();
    final tabs = tabController.state.value.tabs;
    final i = tabController.state.value.selected;
    if (i < 0 || i >= tabs.length) return;
    final tab = tabs[i];
    if (tab.onTabCloseButton != null) {
      tab.onTabCloseButton!();
    } else {
      tabController.closeBy(tab.key);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tabBody = DesktopTab(
        // 顶部一体化栏由 SessionTopBar 提供，内置标签栏不再渲染。
        topBar: const SizedBox.shrink(),
        controller: tabController,
        onWindowCloseButton: handleWindowCloseButton,
        tail: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const AddButton(),
          ],
        ),
        // 选中标签的描边用 TailDesk 金，替换旧的 RustDesk 蓝。
        selectedBorderColor: const Color(0xFFEFB348),
        pageViewBuilder: (pageView) => pageView,
        labelGetter: DesktopTab.tablabelGetter,
        tabBuilder: (key, icon, label, themeConf) => Obx(() {
          final connectionType = ConnectionTypeState.find(key);
          if (!connectionType.isValid()) {
            return Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                icon,
                label,
              ],
            );
          } else {
            final streamType = connectionType.stream_type.value;
            bool secure =
                connectionType.secure.value == ConnectionType.strSecure;
            bool direct =
                connectionType.direct.value == ConnectionType.strDirect;
            String msgConn = getConnectionText(secure, direct, streamType);
            final pathLabel = tailDeskConnectionLabel(streamType);

            final tab = Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                icon,
                Tooltip(
                  message: msgConn,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (tailDeskConnectionShowsSecureGlyph(streamType))
                        SvgPicture.asset(
                          tailDeskConnectionAsset(
                            connectionType.secure.value,
                            streamType,
                            connectionType.direct.value,
                          ),
                          width: themeConf.iconSize,
                          height: themeConf.iconSize,
                        ),
                      if (pathLabel != null)
                        Text(
                          translate(pathLabel),
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w500,
                            color: TdPalette.of(context).accentInk,
                          ),
                        ).paddingOnly(left: 4),
                    ],
                  ).paddingOnly(right: 5),
                ),
                label,
                unreadMessageCountBuilder(UnreadChatCountState.find(key))
                    .marginOnly(left: 4),
              ],
            );

            return Listener(
              onPointerDown: (e) {
                if (e.kind != ui.PointerDeviceKind.mouse) {
                  return;
                }
                final remotePage = tabController.state.value.tabs
                    .firstWhere((tab) => tab.key == key)
                    .page as RemotePage;
                if (remotePage.ffi.ffiModel.pi.isSet.isTrue && e.buttons == 2) {
                  showRightMenu(
                    (CancelFunc cancelFunc) {
                      return _tabMenuBuilder(key, cancelFunc);
                    },
                    target: e.position,
                  );
                }
              },
              child: tab,
            );
          }
        }),
    );
    final child = Scaffold(
      backgroundColor: Theme.of(context).colorScheme.background,
      body: _buildSessionChrome(tabBody),
    );
    final tabWidget = isLinux
        ? buildVirtualWindowFrame(context, child)
        : workaroundWindowBorder(
            context,
            Obx(() => Container(
                  decoration: BoxDecoration(
                    border: Border.all(
                        color: MyTheme.color(context).border!,
                        width: stateGlobal.windowBorderWidth.value),
                  ),
                  child: child,
                )));
    return isMacOS || kUseCompatibleUiMode
        ? tabWidget
        : Obx(() => SubWindowDragToResizeArea(
              key: contentKey,
              child: tabWidget,
              // Specially configured for a better resize area and remote control.
              childPadding: kDragToResizeAreaPadding,
              resizeEdgeSize: stateGlobal.resizeEdgeSize.value,
              enableResizeEdges: subWindowManagerEnableResizeEdges,
              windowId: stateGlobal.windowId,
            ));
  }

  /// 会话窗口 chrome：顶部一体化栏 + 画面；全屏时栏改为覆盖在画面上（鼠标
  /// 移到屏幕顶部才淡出显示）。
  Widget _buildSessionChrome(Widget tabBody) {
    final bar = SessionTopBar(
      controller: tabController,
      onOpenControlCenter: _toggleControlCenter,
      controlCenterOpen: _ccOpen,
      collapsed: _barCollapsed,
      onWindowCloseButton: handleWindowCloseButton,
      tabMenuBuilder: _tabMenuBuilder,
    );
    // Scaffold 给 body 的是松约束（0..max）。这个 Stack 里常驻的
    // Positioned.fill 和「控制中心关闭时的 SizedBox.shrink()」都不会把
    // Stack 撑开，fit 默认 loose 时 Stack 会收缩到 0x0（0.7.0 会话窗口
    // 整窗只剩 Scaffold 底色）。必须显式撑满父级可用空间。
    return Stack(
      fit: StackFit.expand,
      children: [
        Positioned.fill(
          child: Obx(() => stateGlobal.fullscreen.value
              ? Stack(
                  children: [
                    Positioned.fill(child: tabBody),
                    Positioned(top: 0, left: 0, right: 0, child: bar),
                  ],
                )
              : Column(
                  children: [
                    bar,
                    Expanded(child: tabBody),
                  ],
                )),
        ),
        Obx(() {
          final remote = _selectedRemotePage;
          if (!_ccOpen || remote == null) return const SizedBox.shrink();
          return Positioned.fill(
            child: SessionControlCenterOverlay(
              ffi: remote.ffi,
              id: remote.id,
              onClose: _closeControlCenter,
              onDisconnect: _disconnectSelected,
              onCollapseBar: _setBarCollapsed,
              barCollapsed: _barCollapsed,
              onToggleLegacyToolbar: _toggleLegacyToolbar,
              legacyToolbarVisible: _legacyToolbarVisible,
              sessionDuration: () => _sessionStopwatch.elapsed,
              initialGroup: _ccGroup,
            ),
          );
        }),
        // 相对鼠标模式提示：0.7.0 换成自定义顶栏后，原挂在标签栏 tail
        // 上的提示条不再渲染，这里以画面底部居中的浮层形式补回。
        Positioned(
          left: 0,
          right: 0,
          bottom: 12,
          child: IgnorePointer(
            child: Center(
              child: _RelativeMouseModeHint(tabController: tabController),
            ),
          ),
        ),
      ],
    );
  }

  // Note: Some dup code to ../widgets/remote_toolbar
  Widget _tabMenuBuilder(String key, CancelFunc cancelFunc) {
    final List<MenuEntryBase<String>> menu = [];
    const EdgeInsets padding = EdgeInsets.only(left: 8.0, right: 5.0);
    final remotePage = tabController.state.value.tabs
        .firstWhere((tab) => tab.key == key)
        .page as RemotePage;
    final ffi = remotePage.ffi;
    final pi = ffi.ffiModel.pi;
    final perms = ffi.ffiModel.permissions;
    final sessionId = ffi.sessionId;
    final toolbarState = remotePage.toolbarState;
    menu.addAll([
      MenuEntryButton<String>(
        childBuilder: (TextStyle? style) => Obx(() => Text(
              translate(
                  toolbarState.hide.isTrue ? 'Show Toolbar' : 'Hide Toolbar'),
              style: style,
            )),
        proc: () {
          toolbarState.switchHide(sessionId);
          cancelFunc();
        },
        padding: padding,
      ),
    ]);

    if (tabController.state.value.tabs.length > 1) {
      final splitAction = MenuEntryButton<String>(
        childBuilder: (TextStyle? style) => Text(
          translate('Move tab to new window'),
          style: style,
        ),
        proc: () async {
          await DesktopMultiWindow.invokeMethod(
              kMainWindowId,
              kWindowEventMoveTabToNewWindow,
              '${windowId()},$key,$sessionId,RemoteDesktop');
          cancelFunc();
        },
        padding: padding,
      );
      menu.insert(1, splitAction);
    }

    if (perms['restart'] != false &&
        (pi.platform == kPeerPlatformLinux ||
            pi.platform == kPeerPlatformWindows ||
            pi.platform == kPeerPlatformMacOS)) {
      menu.add(MenuEntryButton<String>(
        childBuilder: (TextStyle? style) => Text(
          translate('Restart remote device'),
          style: style,
        ),
        proc: () => showRestartRemoteDevice(
            pi, peerId ?? '', sessionId, ffi.dialogManager),
        padding: padding,
        dismissOnClicked: true,
        dismissCallback: cancelFunc,
      ));
    }

    if (perms['keyboard'] != false && !ffi.ffiModel.viewOnly) {
      menu.add(RemoteMenuEntry.insertLock(sessionId, padding,
          dismissFunc: cancelFunc));

      if (pi.platform == kPeerPlatformLinux || pi.sasEnabled) {
        menu.add(RemoteMenuEntry.insertCtrlAltDel(sessionId, padding,
            dismissFunc: cancelFunc));
      }
    }

    menu.addAll([
      MenuEntryDivider<String>(),
      MenuEntryButton<String>(
        childBuilder: (TextStyle? style) => Text(
          translate('Close'),
          style: style,
        ),
        proc: () async {
          if (await desktopTryShowTabAuditDialogCloseCancelled(
            id: key,
            tabController: tabController,
          )) {
            return;
          }
          tabController.closeBy(key);
          cancelFunc();
        },
        padding: padding,
      )
    ]);

    return mod_menu.PopupMenu<String>(
      items: menu
          .map((entry) => entry.build(
              context,
              const MenuConfig(
                commonColor: _MenuTheme.blueColor,
                height: _MenuTheme.height,
                dividerHeight: _MenuTheme.dividerHeight,
              )))
          .expand((i) => i)
          .toList(),
    );
  }

  void onRemoveId(String id) async {
    if (tabController.state.value.tabs.isEmpty) {
      // Keep calling until the window status is hidden.
      //
      // Workaround for Windows:
      // If you click other buttons and close in msgbox within a very short period of time, the close may fail.
      // `await WindowController.fromWindowId(windowId()).close();`.
      Future<void> loopCloseWindow() async {
        int c = 0;
        final windowController = WindowController.fromWindowId(windowId());
        while (c < 20 &&
            tabController.state.value.tabs.isEmpty &&
            (!await windowController.isHidden())) {
          await windowController.close();
          await Future.delayed(Duration(milliseconds: 100));
          c++;
        }
      }

      loopCloseWindow();
    }
    ConnectionTypeState.delete(id);
    // Clean up relative mouse mode state for this peer.
    stateGlobal.relativeMouseModeState.remove(id);
    _update_remote_count();
  }

  int windowId() {
    return widget.params["windowId"];
  }

  Future<bool> handleWindowCloseButton() async {
    final connLength = tabController.length;
    if (connLength == 1) {
      if (await desktopTryShowTabAuditDialogCloseCancelled(
        id: tabController.state.value.tabs[0].key,
        tabController: tabController,
      )) {
        return false;
      }
    }
    if (connLength <= 1) {
      tabController.clear();
      return true;
    } else {
      final bool res;
      if (!option2bool(kOptionEnableConfirmClosingTabs,
          bind.mainGetLocalOption(key: kOptionEnableConfirmClosingTabs))) {
        res = true;
      } else {
        res = await closeConfirmDialog();
      }
      if (res) {
        tabController.clear();
      }
      return res;
    }
  }

  _update_remote_count() =>
      RemoteCountState.find().value = tabController.length;

  Future<dynamic> _remoteMethodHandler(call, fromWindowId) async {
    debugPrint(
        "[Remote Page] call ${call.method} with args ${call.arguments} from window $fromWindowId");

    dynamic returnValue;
    // for simplify, just replace connectionId
    if (call.method == kWindowEventNewRemoteDesktop) {
      final args = jsonDecode(call.arguments);
      final id = args['id'];
      final switchUuid = args['switch_uuid'];
      final sessionId = args['session_id'];
      final tabWindowId = args['tab_window_id'];
      final display = args['display'];
      final displays = args['displays'];
      final screenRect = parseParamScreenRect(args);
      final prePeerCount = tabController.length;
      Future.delayed(Duration.zero, () async {
        if (stateGlobal.fullscreen.isTrue) {
          await WindowController.fromWindowId(windowId()).setFullscreen(false);
          stateGlobal.setFullscreen(false, procWnd: false);
        }
        await setNewConnectWindowFrame(windowId(), id!, prePeerCount,
            WindowType.RemoteDesktop, display, screenRect);
        Future.delayed(Duration(milliseconds: isWindows ? 100 : 0), () async {
          await windowOnTop(windowId());
        });
      });
      ConnectionTypeState.init(id);
      tabController.add(TabInfo(
        key: id,
        label: id,
        selectedIcon: selectedIcon,
        unselectedIcon: unselectedIcon,
        iconWidget: tabIcon(),
        onTabCloseButton: () async {
          if (await desktopTryShowTabAuditDialogCloseCancelled(
            id: id,
            tabController: tabController,
          )) {
            return;
          }
          tabController.closeBy(id);
        },
        page: RemotePage(
          key: ValueKey(id),
          id: id,
          sessionId: sessionId == null ? null : SessionID(sessionId),
          tabWindowId: tabWindowId,
          display: display,
          displays: displays?.cast<int>(),
          password: args['password'],
          toolbarState: ToolbarState(),
          tabController: tabController,
          switchUuid: switchUuid,
          forceRelay: args['forceRelay'],
          isSharedPassword: args['isSharedPassword'],
          viewOnly: args['viewOnly'] == true,
        ),
      ));
    } else if (call.method == kWindowDisableGrabKeyboard) {
      // ???
    } else if (call.method == "onDestroy") {
      tabController.clear();
    } else if (call.method == kWindowActionRebuild) {
      reloadCurrentWindow();
    } else if (call.method == kWindowEventActiveSession) {
      final jumpOk = tabController.jumpToByKey(call.arguments);
      if (jumpOk) {
        windowOnTop(windowId());
      }
      return jumpOk;
    } else if (call.method == kWindowEventActiveDisplaySession) {
      final args = jsonDecode(call.arguments);
      final id = args['id'];
      final display = args['display'];
      final jumpOk = tabController.jumpToByKeyAndDisplay(id, display);
      if (jumpOk) {
        windowOnTop(windowId());
      }
      return jumpOk;
    } else if (call.method == kWindowEventGetRemoteList) {
      return tabController.state.value.tabs
          .map((e) => e.key)
          .toList()
          .join(',');
    } else if (call.method == kWindowEventGetSessionIdList) {
      return tabController.state.value.tabs
          .map((e) => '${e.key},${(e.page as RemotePage).ffi.sessionId}')
          .toList()
          .join(';');
    } else if (call.method == kWindowEventGetCachedSessionData) {
      // Ready to show new window and close old tab.
      final args = jsonDecode(call.arguments);
      final id = args['id'];
      final close = args['close'];
      RemotePage? remotePage;
      try {
        remotePage = tabController.state.value.tabs
            .firstWhere((tab) => tab.key == id)
            .page as RemotePage;
        returnValue = remotePage.ffi.ffiModel.cachedPeerData.toString();
      } catch (e) {
        debugPrint('Failed to get cached session data: $e');
      }
      if (close && returnValue != null && remotePage != null) {
        remotePage.releaseMacOSInputForTabTransfer();
        closeSessionOnDispose[id] = false;
        tabController.closeBy(id);
      }
    } else if (call.method == kWindowEventRemoteWindowCoords) {
      final remotePage =
          tabController.state.value.selectedTabInfo.page as RemotePage;
      final ffi = remotePage.ffi;
      final displayRect = ffi.ffiModel.displaysRect();
      if (displayRect != null) {
        final wc = WindowController.fromWindowId(windowId());
        Rect? frame;
        try {
          frame = await wc.getFrame();
        } catch (e) {
          debugPrint(
              "Failed to get frame of window $windowId, it may be hidden");
        }
        if (frame != null) {
          ffi.cursorModel.moveLocal(0, 0);
          final coords = RemoteWindowCoords(
              frame,
              CanvasCoords.fromCanvasModel(ffi.canvasModel),
              CursorCoords.fromCursorModel(ffi.cursorModel),
              displayRect);
          returnValue = jsonEncode(coords.toJson());
        }
      }
    } else if (call.method == kWindowEventSetFullscreen) {
      stateGlobal.setFullscreen(call.arguments == 'true');
    }
    _update_remote_count();
    return returnValue;
  }
}

/// A widget that displays a hint in the tab bar when relative mouse mode is active.
/// This helps users remember how to exit relative mouse mode.
class _RelativeMouseModeHint extends StatelessWidget {
  final DesktopTabController tabController;

  const _RelativeMouseModeHint({Key? key, required this.tabController})
      : super(key: key);

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      // Check if there are any tabs
      if (tabController.state.value.tabs.isEmpty) {
        return const SizedBox.shrink();
      }

      // Get current selected tab's RemotePage
      final selectedTabInfo = tabController.state.value.selectedTabInfo;
      if (selectedTabInfo.page is! RemotePage) {
        return const SizedBox.shrink();
      }

      final remotePage = selectedTabInfo.page as RemotePage;
      final String peerId = remotePage.id;

      // Use global state to check relative mouse mode (synced from InputModel).
      // This avoids timing issues with FFI registration.
      final isRelativeMouseMode =
          stateGlobal.relativeMouseModeState[peerId] ?? false;

      if (!isRelativeMouseMode) {
        return const SizedBox.shrink();
      }

      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        margin: const EdgeInsets.only(right: 8),
        decoration: BoxDecoration(
          color: Colors.orange.withOpacity(0.2),
          borderRadius: BorderRadius.circular(4),
          border: Border.all(color: Colors.orange.withOpacity(0.5)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.mouse,
              size: 14,
              color: Colors.orange[700],
            ),
            const SizedBox(width: 4),
            Text(
              translate(
                  'rel-mouse-exit-{${isMacOS ? "Cmd+G" : "Ctrl+Alt"}}-tip'),
              style: TextStyle(
                fontSize: 11,
                color: Colors.orange[700],
              ),
            ),
          ],
        ),
      );
    });
  }
}
