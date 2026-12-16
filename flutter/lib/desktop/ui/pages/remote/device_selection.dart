import 'package:flutter/material.dart';

/// 当前选中的设备（侧栏「我的设备」/「全部设备」/「收藏设备」里点一台设备时写入），
/// 右侧「设备详情」页读它。点设备不再直接连接，而是在详情里点预览图/动作才连接。
class TailDeskDeviceSelection extends ChangeNotifier {
  TailDeskDeviceSelection._();

  static final TailDeskDeviceSelection instance = TailDeskDeviceSelection._();

  String id = '';
  String name = '';
  String platform = '';
  bool online = false;
  bool isSelf = false;
  bool isLan = false;
  bool lanEncrypted = true;

  bool get hasSelection => id.isNotEmpty;

  void select({
    required String id,
    required String name,
    String platform = '',
    bool online = false,
    bool isSelf = false,
    bool isLan = false,
    bool lanEncrypted = true,
  }) {
    this.id = id;
    this.name = name;
    this.platform = platform;
    this.online = online;
    this.isSelf = isSelf;
    this.isLan = isLan;
    this.lanEncrypted = lanEncrypted;
    notifyListeners();
  }
}

/// 平台 → 图标。在线时用强调色（金），离线时灰色。
IconData platformIconFor(String platform) {
  final s = platform.toLowerCase();
  if (s.startsWith('win')) return Icons.desktop_windows_rounded;
  if (s == 'android') return Icons.phone_android_rounded;
  if (s == 'ios' || s == 'iphone' || s == 'ipad') {
    return Icons.phone_iphone_rounded;
  }
  if (s == 'harmony' || s == 'harmonyos') return Icons.phone_android_rounded;
  if (s == 'macos' || s == 'darwin' || s == 'mac' || s == 'osx') {
    return Icons.laptop_mac_rounded;
  }
  if (s == 'linux') return Icons.computer_rounded;
  return Icons.devices_other_rounded;
}

String platformLabelFor(String platform) {
  final s = platform.toLowerCase();
  if (s.startsWith('win')) return 'Windows';
  if (s == 'android') return 'Android';
  if (s == 'ios' || s == 'iphone' || s == 'ipad') return 'iOS';
  if (s == 'harmony' || s == 'harmonyos') return 'HarmonyOS';
  if (s == 'macos' || s == 'darwin' || s == 'mac' || s == 'osx') {
    return 'macOS';
  }
  if (s == 'linux') return 'Linux';
  return '';
}

/// 平台 Logo 图标（真正的系统标志）：Windows 四格窗、Apple 苹果、Android 机器人、
/// Linux 企鹅；颜色由调用方给（在线=金 / 离线=灰）。
class PlatformMark extends StatelessWidget {
  final String platform;
  final double size;
  final Color color;

  const PlatformMark({
    Key? key,
    required this.platform,
    this.size = 20,
    required this.color,
  }) : super(key: key);

  Widget _asset(String asset) => Image.asset(
        asset,
        width: size,
        height: size,
        fit: BoxFit.contain,
        color: color,
        colorBlendMode: BlendMode.srcIn,
      );

  @override
  Widget build(BuildContext context) {
    final s = platform.toLowerCase();
    if (s.startsWith('win')) return _asset('assets/os_windows.png');
    if (s == 'macos' || s == 'darwin' || s == 'mac' || s == 'osx' || s == 'ios' || s == 'iphone' || s == 'ipad') {
      return Icon(Icons.apple, size: size * 1.2, color: color);
    }
    if (s == 'android' || s == 'harmony' || s == 'harmonyos') {
      return Icon(Icons.android, size: size * 1.15, color: color);
    }
    if (s == 'linux') return _asset('assets/os_linux.png');
    return Icon(Icons.devices_other_rounded, size: size, color: color);
  }
}
