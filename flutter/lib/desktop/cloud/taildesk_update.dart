import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:pub_semver/pub_semver.dart';
import 'package:taildesk/common.dart';
import 'package:taildesk/desktop/cloud/taildesk_cloud_api.dart';
import 'package:taildesk/models/platform_model.dart';

/// TailDesk 客户端自更新检查。
///
/// 不依赖 RustDesk 官方更新服务器（GitHub），而是问自家云端：
///   GET {baseUrl}/api/update/latest  →  {version, url, ...}
/// 云端从 R2 里挑出最新的 TailDesk-x.y.z-setup.exe。这里只读一个很小的 JSON，
/// 把云端版本号与本机 `bind.mainGetVersion()` 比较；有新版时把下载地址暴露给 UI。
class TailDeskUpdate extends ChangeNotifier {
  TailDeskUpdate._();
  static final TailDeskUpdate instance = TailDeskUpdate._();

  static const Duration _timeout = Duration(seconds: 8);

  bool checking = false;
  String? latestVersion;
  String? downloadUrl;
  String? error;
  DateTime? checkedAt;

  /// 该平台还没发布过安装包（云端 404）。
  bool noReleaseForPlatform = false;

  bool get hasUpdate =>
      latestVersion != null && latestVersion!.isNotEmpty && downloadUrl != null;

  /// 预发布版本按语义版本排序，忽略构建号。
  static bool isNewer(String a, String b) {
    Version parse(String raw) {
      final value = raw.trim().replaceFirst(RegExp(r'^[vV]'), '').split('+').first;
      return Version.parse(value);
    }

    try {
      return parse(a) > parse(b);
    } on FormatException {
      return false;
    }
  }

  /// 当前平台名，与云端 /api/update/latest?platform= 的取值一致。
  static String currentPlatform() {
    final os = Platform.operatingSystem.toLowerCase();
    if (os == 'android') return 'android';
    if (os == 'ios') return 'ios';
    if (os == 'macos' || os == 'darwin') return 'macos';
    if (os == 'linux') return 'linux';
    return 'windows';
  }

  /// 拉一次最新版本信息。失败时保留上一次「有新版」的结果，只是记录 error。
  Future<void> check() async {
    if (checking) return;
    checking = true;
    error = null;
    notifyListeners();
    try {
      var base = TailDeskCloudApi.instance.baseUrlSync.trim();
      while (base.endsWith('/')) {
        base = base.substring(0, base.length - 1);
      }
      final platform = currentPlatform();
      // 当前版本本身是预发布（如 1.0.0-beta.1）时，显式带 channel=beta 接收后续 beta；
      // 稳定版用户不带，服务端只返回稳定版，避免被推送到 beta。
      final current = (await bind.mainGetVersion()).trim();
      final channel = current.contains('-') ? '&channel=beta' : '';
      final uri =
          Uri.parse('$base/api/update/latest?platform=$platform$channel');
      final response = await http
          .get(uri, headers: const {'Accept': 'application/json'})
          .timeout(_timeout);
      if (response.statusCode == 404) {
        // 该平台暂未发布安装包（比如 Android / Linux 还没出包）：正常情况，不算错误。
        checkedAt = DateTime.now();
        latestVersion = null;
        downloadUrl = null;
        noReleaseForPlatform = true;
        return;
      }
      noReleaseForPlatform = false;
      if (response.statusCode != 200) {
        throw Exception('HTTP ${response.statusCode}');
      }
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      final map = decoded is Map
          ? Map<String, dynamic>.from(decoded)
          : const <String, dynamic>{};
      final rawVersion = (map['version'] ?? map['tag_name'] ?? '').toString();
      final version = rawVersion.replaceFirst(RegExp(r'^[vV]'), '');
      final url = (map['url'] ?? '').toString();
      if (version.isEmpty || url.isEmpty) {
        throw Exception('bad update payload');
      }
      checkedAt = DateTime.now();
      if (isNewer(version, current)) {
        latestVersion = version;
        downloadUrl = url;
      } else {
        latestVersion = null;
        downloadUrl = null;
      }
    } catch (_) {
      error = '检查更新失败，请稍后再试';
    } finally {
      checking = false;
      notifyListeners();
    }
  }
}
