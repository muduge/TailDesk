import 'package:flutter/material.dart';
import 'package:taildesk/common.dart';
import 'package:taildesk/consts.dart';
import 'package:taildesk/desktop/pages/desktop_home_page.dart';
import 'package:taildesk/desktop/pages/taildesk_main_page.dart';
import 'package:taildesk/desktop/pages/desktop_setting_page.dart';
import 'package:taildesk/desktop/ui/pages/settings/settings_page.dart';
import 'package:taildesk/desktop/ui/tokens.dart';
import 'package:taildesk/desktop/widgets/tabbar_widget.dart';
import 'package:taildesk/models/platform_model.dart';
import 'package:taildesk/models/state_model.dart';
import 'package:get/get.dart';
import 'package:window_manager/window_manager.dart';
// import 'package:flutter/services.dart';

import '../../common/shared_state.dart';

class DesktopTabPage extends StatefulWidget {
  const DesktopTabPage({Key? key}) : super(key: key);

  @override
  State<DesktopTabPage> createState() => _DesktopTabPageState();

  /// 旧设置页的 tab 标识 → 新设置页的 tab 标识。
  static SettingsTabId _settingsTabFor(SettingsTabKey key) {
    switch (key) {
      case SettingsTabKey.general:
        return SettingsTabId.general;
      case SettingsTabKey.safety:
        return SettingsTabId.security;
      case SettingsTabKey.display:
        return SettingsTabId.display;
      case SettingsTabKey.printer:
        return SettingsTabId.printer;
      case SettingsTabKey.about:
        return SettingsTabId.about;
    }
  }

  static void onAddSetting(
      {SettingsTabKey initialPage = SettingsTabKey.general}) {
    try {
      // 新主界面在场时，顶部设置图标统一进入新设置页（同一个外壳的
      // `_nav = 3`），不再追加旧 DesktopSettingPage tab。
      if (Get.isRegistered<TailDeskMainController>()) {
        Get.find<TailDeskMainController>()
            .openSettings(_settingsTabFor(initialPage));
        return;
      }
      // 回退：旧首页/旧设置页仍保留，没有新外壳时走原路径。
      DesktopTabController tabController = Get.find<DesktopTabController>();
      tabController.add(TabInfo(
          key: kTabLabelSettingPage,
          label: kTabLabelSettingPage,
          selectedIcon: Icons.build_sharp,
          unselectedIcon: Icons.build_outlined,
          page: DesktopSettingPage(
            key: const ValueKey(kTabLabelSettingPage),
            initialTabkey: initialPage,
          )));
    } catch (e) {
      debugPrintStack(label: '$e');
    }
  }
}

class _DesktopTabPageState extends State<DesktopTabPage> {
  final tabController = DesktopTabController(tabType: DesktopTabType.main);
  final mainController = TailDeskMainController();

  _DesktopTabPageState() {
    RemoteCountState.init();
    Get.put<DesktopTabController>(tabController);
    Get.put<TailDeskMainController>(mainController);
    tabController.add(TabInfo(
        key: kTabLabelHomePage,
        label: kTabLabelHomePage,
        selectedIcon: Icons.home_sharp,
        unselectedIcon: Icons.home_outlined,
        closable: false,
        // 被控页要的两个上层入口在这里装配：设置页跳转 + 固定密码对话框。
        // 放在外壳里，`host_page.dart` 就不必反向 import 这两个页面
        // （否则会和 desktop_tab_page → taildesk_main_page 闭环）。
        page: TailDeskMainPage(
          key: const ValueKey(kTabLabelHomePage),
          controller: mainController,
          onOpenSettings: () =>
              mainController.openSettings(SettingsTabId.security),
          openSetPassword: setPasswordDialog,
        )));
    if (bind.isIncomingOnly()) {
      tabController.onSelected = (key) {
        if (key == kTabLabelHomePage) {
          windowManager.setSize(getIncomingOnlyHomeSize());
          setResizable(false);
        } else {
          windowManager.setSize(getIncomingOnlySettingsSize());
          setResizable(true);
        }
      };
    }
  }

  @override
  void initState() {
    super.initState();
    // HardwareKeyboard.instance.addHandler(_handleKeyEvent);
  }

  /*
  bool _handleKeyEvent(KeyEvent event) {
    if (!mouseIn && event is KeyDownEvent) {
      print('key down: ${event.logicalKey}');
      shouldBeBlocked(_block, canBeBlocked);
    }
    return false; // allow it to propagate
  }
  */

  @override
  void dispose() {
    // HardwareKeyboard.instance.removeHandler(_handleKeyEvent);
    Get.delete<DesktopTabController>();
    Get.delete<TailDeskMainController>();
    mainController.dispose();

    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tabWidget = Container(
        child: Scaffold(
            backgroundColor: Theme.of(context)
                    .extension<TdPalette>()
                    ?.bgApp ??
                const Color(0xFFF5F7FB),
            body: DesktopTab(
              controller: tabController,
              // 顶栏左侧的小图标去掉（侧栏已经有 TailDesk 的 logo）。
              showLogo: false,
              tail: Offstage(
                offstage: bind.isIncomingOnly() || bind.isDisableSettings(),
                child: ActionIcon(
                  message: 'Settings',
                  icon: IconFont.menu,
                  onTap: DesktopTabPage.onAddSetting,
                  isClose: false,
                ),
              ),
            )));
    return isMacOS || kUseCompatibleUiMode
        ? tabWidget
        : Obx(
            () => DragToResizeArea(
              resizeEdgeSize: stateGlobal.resizeEdgeSize.value,
              enableResizeEdges: windowManagerEnableResizeEdges,
              child: tabWidget,
            ),
          );
  }
}
