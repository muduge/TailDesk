// 远程会话屏幕方向控制（仅 Android 生效）。
//
// 背景：Android 进入远程会话后默认横屏，横屏下被控桌面画面更大；但单手握持、
// 竖屏看文档/表格等场景需要竖屏。方向集中在本类里管理，避免各处重复调用：
//   * 会话页 initState  -> enterLandscape()：进入即横屏（保持既有行为）
//   * 工具栏旋转按钮     -> toggle()：横屏 <-> 竖屏 即时切换，不重连、不打断画面
//   * 会话页 dispose     -> restore()：交还给系统（允许全部方向，即 manifest 默认）
// 桌面端（Windows/Linux/macOS）不会调用本类，避免影响窗口布局。
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class SessionOrientation {
  SessionOrientation._();

  static const List<DeviceOrientation> _landscape = <DeviceOrientation>[
    DeviceOrientation.landscapeLeft,
    DeviceOrientation.landscapeRight,
  ];
  static const List<DeviceOrientation> _portrait = <DeviceOrientation>[
    DeviceOrientation.portraitUp,
    DeviceOrientation.portraitDown,
  ];

  /// 当前会话是否处于横屏状态。默认横屏（进入会话时的初始状态）。
  static bool landscape = true;

  /// 进入会话：默认横屏。
  static Future<void> enterLandscape() async {
    landscape = true;
    await _apply(_landscape);
  }

  /// 横屏 <-> 竖屏切换，返回切换后的状态（true = 横屏）。
  /// [landscape] 在 await 之前就更新，调用方可以立即 setState 刷新图标。
  static Future<bool> toggle() async {
    landscape = !landscape;
    await _apply(landscape ? _landscape : _portrait);
    return landscape;
  }

  /// 退出会话：恢复系统默认方向。
  static Future<void> restore() async {
    landscape = true;
    await _apply(DeviceOrientation.values);
  }

  static Future<void> _apply(List<DeviceOrientation> orientations) async {
    try {
      await SystemChrome.setPreferredOrientations(orientations);
    } catch (e) {
      // 部分 Android 版本（大屏 / 折叠屏 / targetSdk 36+）会拒绝该调用，
      // 忽略即可：方向切换失败不影响远程画面与输入。
      debugPrint('SessionOrientation: setPreferredOrientations failed: $e');
    }
  }
}
