import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import '../../common/taildesk_http.dart';
import 'package:taildesk/models/platform_model.dart';

/// 本地选项 key（与项目既有约定一致：都用 `bind.mainGetLocalOption` 读写）。
const String kTailDeskCloudUrlOption = 'taildesk-cloud-url';
const String kTailDeskCloudTokenOption = 'taildesk-cloud-token';
const String kTailDeskCloudUserOption = 'taildesk-cloud-user';
const String kTailDeskCloudExpiresOption = 'taildesk-cloud-expires';

/// 内置云端地址：本地没配置 `taildesk-cloud-url` 时默认用它。
/// 用绑定的自定义域名（`workers.dev` 在国内多数网络不可达）。
/// 用户可以在登录对话框里改成自建 Worker 的地址。
const String kTailDeskCloudDefaultUrl = 'https://taildesk.muduge.cc.cd';

/// 云端调用失败时抛出的异常。UI 直接展示 [message]。
class TailDeskCloudException implements Exception {
  final String message;

  /// 响应体里带 `totp_required: true` 时为 true（登录需要 / 验证码错误）。
  final bool? totpRequired;

  const TailDeskCloudException(this.message, {this.totpRequired});

  @override
  String toString() => message;
}

/// 云端地址簿条目。
///
/// 字段与 `GET /api/addressbook` 返回的 `items[]` 一一对应：
/// `{device_id, name, server, perms, updated_at}`。
class CloudAddress {
  final String deviceId;
  final String name;
  final String server;
  final int perms;

  /// 服务端维护的更新时间（毫秒时间戳）。保存时不会上传。
  final int updatedAt;

  const CloudAddress({
    required this.deviceId,
    this.name = '',
    this.server = '',
    this.perms = 0,
    this.updatedAt = 0,
  });

  factory CloudAddress.fromJson(Map<String, dynamic> json) {
    return CloudAddress(
      deviceId: _asString(json['device_id']),
      name: _asString(json['name']),
      server: _asString(json['server']),
      perms: _asInt(json['perms']),
      updatedAt: _asInt(json['updated_at']),
    );
  }

  /// 用于 `POST /api/addressbook` 的请求体：`{device_id, name, server, perms}`。
  /// 服务端是合并语义（省略字段 = 保留旧值），所以这里始终带全字段，
  /// 空串 / 0 即「明确清空」。
  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'device_id': deviceId,
      'name': name,
      'server': server,
      'perms': perms,
    };
  }

  CloudAddress copyWith({
    String? deviceId,
    String? name,
    String? server,
    int? perms,
    int? updatedAt,
  }) {
    return CloudAddress(
      deviceId: deviceId ?? this.deviceId,
      name: name ?? this.name,
      server: server ?? this.server,
      perms: perms ?? this.perms,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }
}

/// TOTP 绑定信息（`GET /api/totp/setup`）。
class TotpSetup {
  final String secret;
  final String uri;

  const TotpSetup({required this.secret, required this.uri});

  factory TotpSetup.fromJson(Map<String, dynamic> json) {
    return TotpSetup(
      secret: _asString(json['secret']).trim(),
      uri: _asString(json['uri']).trim(),
    );
  }
}

/// `GET /api/me` 的返回：`{username, totp_enabled}`。
class MeInfo {
  final String username;
  final bool totpEnabled;

  const MeInfo({required this.username, this.totpEnabled = false});

  factory MeInfo.fromJson(Map<String, dynamic> json) {
    final raw = json['totp_enabled'];
    final enabled = raw == true || raw == 1 || raw == 'true' || raw == '1';
    return MeInfo(
      username: _asString(json['username']),
      totpEnabled: enabled,
    );
  }
}

/// 云端「我的设备」条目（`GET /api/devices` 的 `items[]`）。
///
/// 字段：`{device_id, name, platform, last_seen}`；[lastSeen] 是毫秒时间戳。
class CloudDevice {
  final String deviceId;
  final String name;
  final String platform;
  final int lastSeen;

  const CloudDevice({
    required this.deviceId,
    this.name = '',
    this.platform = '',
    this.lastSeen = 0,
  });

  factory CloudDevice.fromJson(Map<String, dynamic> json) {
    return CloudDevice(
      deviceId: _asString(json['device_id']),
      name: _asString(json['name']),
      platform: _asString(json['platform']),
      lastSeen: _asInt(json['last_seen']),
    );
  }
}

String _asString(dynamic value) {
  if (value == null) return '';
  if (value is String) return value;
  if (value is Map || value is List) {
    try {
      return jsonEncode(value);
    } catch (_) {}
  }
  return value.toString();
}

int _asInt(dynamic value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value.trim()) ?? 0;
  return 0;
}

/// 云端账号 / 地址簿的 HTTP 客户端（单例）。
///
/// 只依赖 `http` + `dart:convert`。成功后 session 存在本地选项里；
/// 继承 [ChangeNotifier]，登录 / 退出 / 切换服务器时通知界面刷新。
class TailDeskCloudApi extends ChangeNotifier {
  TailDeskCloudApi._();

  static final TailDeskCloudApi instance = TailDeskCloudApi._();

  /// 所有请求的超时时间。
  static const Duration requestTimeout = Duration(seconds: 8);

  /// 心跳周期。
  ///
  /// 后端写入节流是「距上次写入超过 60 秒才写」，所以客户端必须**快于** 60 秒
  /// （这里用 30 秒），否则相邻两拍的时间差会被节流卡到约 120 秒，在线状态会抖。
  static const Duration heartbeatInterval = Duration(seconds: 30);

  Timer? _heartbeatTimer;
  bool _heartbeatWanted = false;
  bool _heartbeatInFlight = false;
  FutureOr<String> Function()? _heartbeatDeviceIdProvider;
  String? Function()? _heartbeatNameProvider;
  String? Function()? _heartbeatPlatformProvider;

  // ------------------------------------------------------------ 本地选项

  String _readOption(String key) {
    try {
      return bind.mainGetLocalOption(key: key);
    } catch (_) {
      return '';
    }
  }

  Future<void> _writeOption(String key, String value) async {
    try {
      await bind.mainSetLocalOption(key: key, value: value);
    } catch (e) {
      throw TailDeskCloudException('写入本地配置失败：$e');
    }
  }

  /// 同步读取服务器地址（去首尾空白、去末尾斜杠）。UI 构建时用。
  /// 本地没配置时回落到内置默认地址。
  String get baseUrlSync {
    var v = _readOption(kTailDeskCloudUrlOption).trim();
    if (v.isEmpty) v = kTailDeskCloudDefaultUrl;
    while (v.endsWith('/')) {
      v = v.substring(0, v.length - 1);
    }
    return v;
  }

  /// 服务器地址，例如 `https://taildesk-cloud.xxx.workers.dev`。
  Future<String> get baseUrl => Future<String>.value(baseUrlSync);

  Future<void> setBaseUrl(String url) async {
    var v = url.trim();
    while (v.endsWith('/')) {
      v = v.substring(0, v.length - 1);
    }
    final before = baseUrlSync;
    if (before != v) {
      // 换服务器时旧 token 属于旧服务器，必须先清掉，绝不带到新地址。
      await _clearSession();
    }
    await _writeOption(kTailDeskCloudUrlOption, v);
    if (before != v) {
      notifyListeners();
      // 切换服务器后需要重新向新服务器心跳。
      _syncHeartbeat();
    }
  }

  /// 同步读取 token。未登录返回 null。
  String? get tokenSync {
    final v = _readOption(kTailDeskCloudTokenOption).trim();
    return v.isEmpty ? null : v;
  }

  Future<String?> get token => Future<String?>.value(tokenSync);

  /// 同步读取用户名。未登录返回空串。
  String get usernameSync => _readOption(kTailDeskCloudUserOption).trim();

  Future<String?> get username {
    final v = usernameSync;
    return Future<String?>.value(v.isEmpty ? null : v);
  }

  /// 是否有有效登录态：token 非空，且（有记录过期时间时）尚未过期。
  bool get isLoggedIn {
    if (tokenSync == null) return false;
    final rawExpires = _readOption(kTailDeskCloudExpiresOption).trim();
    final expires =
        int.tryParse(rawExpires) ?? double.tryParse(rawExpires)?.toInt();
    if (expires != null &&
        expires > 0 &&
        expires <= DateTime.now().millisecondsSinceEpoch) {
      return false;
    }
    return true;
  }

  /// 最近一次从 `/api/devices` 拿到的设备列表缓存（用于「最近/收藏」判断云端在线）。
  List<CloudDevice> _deviceCache = const [];

  /// 缓存的云端设备列表（只读）。
  List<CloudDevice> get devicesSync => _deviceCache;

  /// 某台设备是否最近在线（云端心跳 120 秒内上报过）。
  bool isDeviceOnline(String deviceId, {int windowMs = 180000}) {
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final d in _deviceCache) {
      if (d.deviceId == deviceId) {
        return d.lastSeen > 0 && now - d.lastSeen < windowMs;
      }
    }
    return false;
  }

  Future<void> _refreshDeviceCache() async {
    if (!isLoggedIn || baseUrlSync.isEmpty) return;
    try {
      await listDevices();
    } catch (_) {
      // 离线/未登录/网络失败时保留旧缓存，不打扰界面。
    }
  }

  Future<void> _clearSession() async {
    try {
      await bind.mainSetLocalOption(key: kTailDeskCloudTokenOption, value: '');
    } catch (_) {}
    try {
      await bind.mainSetLocalOption(key: kTailDeskCloudUserOption, value: '');
    } catch (_) {}
    try {
      await bind.mainSetLocalOption(key: kTailDeskCloudExpiresOption, value: '');
    } catch (_) {}
    _deviceCache = const [];
    notifyListeners();
    // 登录态没了就停掉心跳（_heartbeatWanted 保留，重新登录后会恢复）。
    _syncHeartbeat();
  }

  // ------------------------------------------------------------ 请求封装

  Future<Map<String, dynamic>> _request(
    String method,
    String path, {
    Map<String, String>? query,
    Map<String, dynamic>? body,
    bool auth = true,
    bool expiredMessageOn401 = true,
  }) async {
    final base = baseUrlSync;
    if (base.isEmpty) {
      throw const TailDeskCloudException('尚未配置云端服务器地址');
    }
    final Uri uri;
    try {
      final parsed = Uri.parse('$base$path');
      uri = query == null ? parsed : parsed.replace(queryParameters: query);
    } catch (_) {
      throw const TailDeskCloudException('云端服务器地址格式不正确');
    }

    final headers = <String, String>{'Accept': 'application/json'};
    if (method == 'POST' || body != null) {
      headers['Content-Type'] = 'application/json; charset=utf-8';
    }
    if (auth) {
      final t = tokenSync;
      if (t == null) {
        throw const TailDeskCloudException('请先登录云端账号');
      }
      headers['Authorization'] = 'Bearer $t';
    }

    http.Response response;
    try {
      final Future<http.Response> pending;
      final client = tailDeskCloudClient;
      switch (method) {
        case 'GET':
          pending = client.get(uri, headers: headers);
          break;
        case 'POST':
          pending = client.post(
            uri,
            headers: headers,
            body: jsonEncode(body ?? const <String, dynamic>{}),
          );
          break;
        case 'DELETE':
          pending = client.delete(uri, headers: headers);
          break;
        default:
          throw ArgumentError('unsupported method: $method');
      }
      response = await pending.timeout(requestTimeout);
    } on TimeoutException {
      throw const TailDeskCloudException('请求超时，请检查网络或云端服务器地址');
    } on TailDeskCloudException {
      rethrow;
    } catch (e) {
      throw TailDeskCloudException('无法连接云端服务：$e');
    }

    Map<String, dynamic> data = const <String, dynamic>{};
    if (response.bodyBytes.isNotEmpty) {
      try {
        final decoded = jsonDecode(utf8.decode(response.bodyBytes,
            allowMalformed: true));
        if (decoded is Map) {
          data = Map<String, dynamic>.from(decoded);
        }
      } catch (_) {
        data = const <String, dynamic>{};
      }
    }

    final code = response.statusCode;
    if (code >= 200 && code < 300) return data;

    final rawError = data['error'];
    final serverError =
        rawError is String && rawError.trim().isNotEmpty ? rawError.trim() : '';
    final rawTotpRequired = data['totp_required'];
    final bool? totpRequired = rawTotpRequired is bool ? rawTotpRequired : null;

    if (code == 401 && auth) {
      await _clearSession();
      if (expiredMessageOn401) {
        throw const TailDeskCloudException('登录已过期，请重新登录');
      }
      throw TailDeskCloudException(
        serverError.isNotEmpty ? _localizeServerError(serverError) : '登录已过期，请重新登录',
        totpRequired: totpRequired,
      );
    }
    if (serverError.isNotEmpty) {
      throw TailDeskCloudException(_localizeServerError(serverError),
          totpRequired: totpRequired);
    }
    switch (code) {
      case 400:
        throw TailDeskCloudException('请求参数不合法', totpRequired: totpRequired);
      case 401:
        throw TailDeskCloudException('用户名或密码错误', totpRequired: totpRequired);
      case 403:
        throw TailDeskCloudException('没有权限执行该操作', totpRequired: totpRequired);
      case 404:
        throw TailDeskCloudException('云端接口不存在', totpRequired: totpRequired);
      case 409:
        throw TailDeskCloudException('用户名已被占用', totpRequired: totpRequired);
      default:
        if (code >= 500) {
          throw TailDeskCloudException('云端服务异常（HTTP $code）',
              totpRequired: totpRequired);
        }
        throw TailDeskCloudException('请求失败（HTTP $code）',
            totpRequired: totpRequired);
    }
  }

  // ------------------------------------------------------------ 账号接口

  /// `POST /api/register`：用户名 3–32 位 `[A-Za-z0-9_.-]`，密码 ≥ 8。
  Future<void> register(String u, String p) async {
    await _request(
      'POST',
      '/api/register',
      body: {'username': u.trim(), 'password': p},
      auth: false,
    );
  }

  /// `POST /api/login`：成功后保存 token / username / expires_at。
  ///
  /// 账号启用 TOTP 时，[totp] 传认证器生成的 6 位验证码；否则服务端返回
  /// 401 且异常带 [TailDeskCloudException.totpRequired] == true。
  Future<void> login(String u, String p, {String? totp}) async {
    final body = <String, dynamic>{'username': u.trim(), 'password': p};
    final code = totp?.trim() ?? '';
    if (code.isNotEmpty) body['totp'] = code;
    final data = await _request(
      'POST',
      '/api/login',
      body: body,
      auth: false,
    );
    final newToken = _asString(data['token']).trim();
    if (newToken.isEmpty) {
      throw const TailDeskCloudException('登录响应缺少 token');
    }
    final name = _asString(data['username']).trim();
    final expires = data['expires_at'];
    final expiresValue = expires == null
        ? ''
        : (expires is num ? expires.toInt().toString() : expires.toString());
    await _writeOption(kTailDeskCloudTokenOption, newToken);
    await _writeOption(kTailDeskCloudUserOption, name.isEmpty ? u.trim() : name);
    await _writeOption(kTailDeskCloudExpiresOption, expiresValue);
    notifyListeners();
    // 登录成功后立即发首包心跳（如果心跳已开启）。
    _syncHeartbeat();
  }

  /// `POST /api/logout`。无论服务端 / 网络是否成功，本地登录态都会清掉。
  Future<void> logout() async {
    try {
      if (tokenSync != null) {
        await _request('POST', '/api/logout');
      }
    } on TailDeskCloudException {
      // 本地退出不受影响
    } finally {
      await _clearSession();
    }
  }

  /// `GET /api/me` → `{username}`。
  Future<String> me() async {
    return (await meInfo()).username;
  }

  /// `GET /api/me` → `{username, totp_enabled}`。
  Future<MeInfo> meInfo() async {
    final data = await _request('GET', '/api/me');
    return MeInfo.fromJson(data);
  }

  /// 是否已开启 TOTP（读 `GET /api/me` 的 `totp_enabled`）。
  Future<bool> totpEnabled() async {
    return (await meInfo()).totpEnabled;
  }

  // ------------------------------------------------------------ TOTP 接口

  /// `GET /api/totp/setup` → `{secret, uri}`；已启用时服务端返回 409。
  Future<TotpSetup> totpSetup() async {
    final data = await _request('GET', '/api/totp/setup');
    final setup = TotpSetup.fromJson(data);
    if (setup.secret.isEmpty && setup.uri.isEmpty) {
      throw const TailDeskCloudException('TOTP 设置响应缺少密钥');
    }
    return setup;
  }

  /// `POST /api/totp/enable` `{code}`：用验证码确认绑定。
  Future<void> totpEnable(String code) async {
    await _request(
      'POST',
      '/api/totp/enable',
      body: {'code': code.trim()},
    );
  }

  /// `POST /api/totp/disable` `{code}`：用验证码关闭双因素认证。
  Future<void> totpDisable(String code) async {
    await _request(
      'POST',
      '/api/totp/disable',
      body: {'code': code.trim()},
    );
  }

  /// `GET /api/health` → `{ok, service, version}`。
  Future<Map<String, dynamic>> health() async {
    return _request('GET', '/api/health', auth: false);
  }

  // ------------------------------------------------------------ 地址簿接口

  /// `GET /api/addressbook` → `{items: [...]}`。
  Future<List<CloudAddress>> loadAddressBook() async {
    final data = await _request('GET', '/api/addressbook');
    final raw = data['items'];
    final items = <CloudAddress>[];
    if (raw is List) {
      for (final item in raw) {
        if (item is Map) {
          items.add(CloudAddress.fromJson(Map<String, dynamic>.from(item)));
        }
      }
    }
    return items;
  }

  /// `POST /api/addressbook`（upsert）。
  Future<void> saveAddress(CloudAddress a) async {
    final id = a.deviceId.trim();
    if (id.isEmpty) {
      throw const TailDeskCloudException('设备 ID 不能为空');
    }
    final body = a.toJson();
    body['device_id'] = id;
    await _request('POST', '/api/addressbook', body: body);
  }

  /// `DELETE /api/addressbook?device_id=xxx`。
  Future<void> deleteAddress(String deviceId) async {
    final id = deviceId.trim();
    if (id.isEmpty) {
      throw const TailDeskCloudException('设备 ID 不能为空');
    }
    await _request('DELETE', '/api/addressbook', query: {'device_id': id});
  }

  // ------------------------------------------------------------ 设备接口

  /// `POST /api/devices`：心跳 / 登记本机。
  Future<void> heartbeatDevice(
    String deviceId, {
    String? name,
    String? platform,
  }) async {
    final id = deviceId.trim();
    if (id.isEmpty) {
      throw const TailDeskCloudException('设备 ID 不能为空');
    }
    final body = <String, dynamic>{'device_id': id};
    if (name != null && name.isNotEmpty) body['name'] = name;
    if (platform != null && platform.isNotEmpty) body['platform'] = platform;
    await _request('POST', '/api/devices', body: body);
  }

  /// `GET /api/devices` → `{items: [{device_id, name, platform, last_seen}]}`。
  Future<List<CloudDevice>> listDevices() async {
    final data = await _request('GET', '/api/devices');
    final raw = data['items'];
    final items = <CloudDevice>[];
    if (raw is List) {
      for (final item in raw) {
        if (item is Map) {
          items.add(CloudDevice.fromJson(Map<String, dynamic>.from(item)));
        }
      }
    }
    // 同一台设备换 tailcat 地址后会留下多条（device_id 不同、名称和平台相同），
    // 这里按「名称+平台」只保留 last_seen 最新的一条作为兜底（服务端也会去重）。
    final seenNames = <String>{};
    final deduped = <CloudDevice>[];
    for (final d in items) {
      final name = d.name.trim().toLowerCase();
      if (name.isNotEmpty) {
        final key = '$name\u0000${d.platform.toLowerCase()}';
        if (!seenNames.add(key)) continue;
      }
      deduped.add(d);
    }
    items
      ..clear()
      ..addAll(deduped);
    final changed = items.length != _deviceCache.length ||
        List.generate(items.length, (i) {
          final a = items[i];
          final b = _deviceCache[i];
          return a.deviceId == b.deviceId &&
              a.lastSeen == b.lastSeen &&
              a.name == b.name;
        }).any((same) => !same);
    _deviceCache = List<CloudDevice>.unmodifiable(items);
    if (changed) notifyListeners();
    return items;
  }

  // ------------------------------------------------------------ 心跳管理

  /// 开启心跳：登录态有效且配置了服务器时，立即发一次，之后每
  /// [heartbeatInterval] 一次；退出登录 / 登录过期时自动停，切换服务器后
  /// 立即向新服务器补发一次。
  ///
  /// [deviceIdProvider] 每次心跳时调用，返回空串则跳过本次；
  /// [nameProvider] / [platformProvider] 提供设备名与平台，可为空。
  void startHeartbeat({
    required FutureOr<String> Function() deviceIdProvider,
    String? Function()? nameProvider,
    String? Function()? platformProvider,
  }) {
    _heartbeatDeviceIdProvider = deviceIdProvider;
    _heartbeatNameProvider = nameProvider;
    _heartbeatPlatformProvider = platformProvider;
    _heartbeatWanted = true;
    _syncHeartbeat();
  }

  /// 停止心跳并取消定时器（外壳 dispose / 退出应用时调用）。
  void stopHeartbeat() {
    _heartbeatWanted = false;
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
    _heartbeatDeviceIdProvider = null;
    _heartbeatNameProvider = null;
    _heartbeatPlatformProvider = null;
  }

  /// 按当前登录态 / 服务器地址重建定时器；可安全重复调用。
  void _syncHeartbeat() {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
    if (!_heartbeatWanted || !isLoggedIn || baseUrlSync.isEmpty) return;
    _heartbeatTimer = Timer.periodic(
      heartbeatInterval,
      (_) => unawaited(_sendHeartbeat()),
    );
    // 首包要快：登录后不等 60 秒。
    unawaited(_sendHeartbeat());
  }

  Future<void> _sendHeartbeat() async {
    if (!_heartbeatWanted) return;
    if (!isLoggedIn || baseUrlSync.isEmpty) {
      // 登录态已过期 / 服务器地址被清空：停掉定时器，避免空转。
      _heartbeatTimer?.cancel();
      _heartbeatTimer = null;
      return;
    }
    if (_heartbeatInFlight) return;
    final deviceIdProvider = _heartbeatDeviceIdProvider;
    if (deviceIdProvider == null) return;
    _heartbeatInFlight = true;
    try {
      final id = (await deviceIdProvider()).trim();
      if (id.isEmpty) return;
      String? name;
      String? platform;
      try {
        name = _heartbeatNameProvider?.call();
      } catch (_) {}
      try {
        platform = _heartbeatPlatformProvider?.call();
      } catch (_) {}
      await heartbeatDevice(id, name: name, platform: platform);
      // 心跳成功顺带刷新设备列表缓存：最近/收藏里的"在线"状态靠它判断。
      unawaited(_refreshDeviceCache());
    } on TailDeskCloudException catch (e) {
      debugPrint('cloud heartbeat failed: ${e.message}');
    } catch (e) {
      debugPrint('cloud heartbeat failed: $e');
    } finally {
      _heartbeatInFlight = false;
    }
  }

  @override
  void dispose() {
    stopHeartbeat();
    super.dispose();
  }
}

/// 把 Worker 返回的英文错误映射成中文；映射不到就保留原文，避免吞信息。
String _localizeServerError(String english) {
  final e = english.toLowerCase();
  bool has(String s) => e.contains(s);
  if (has('invalid username or password')) return '用户名或密码错误';
  if (has('totp required')) return '需要双因素验证码';
  if (has('invalid totp code')) return '验证码不正确';
  if (has('username exists')) return '用户名已被占用';
  if (has('invalid username')) return '用户名格式不正确';
  if (has('invalid password')) return '密码格式不正确';
  if (has('invalid device_id')) return '设备地址不合法';
  if (has('invalid perms')) return '权限值不合法';
  if (has('invalid name') || has('invalid server')) return '字段内容不合法';
  if (has('totp already enabled')) return '双因素认证已经开启';
  if (has('totp not set up')) return '请先获取绑定信息';
  if (has('totp not enabled')) return '双因素认证尚未开启';
  if (has('unauthorized')) return '登录已过期，请重新登录';
  if (has('request body too large')) return '请求内容过大';
  if (has('invalid json body')) return '请求格式不正确';
  if (has('method not allowed')) return '不支持的请求方式';
  if (has('not found')) return '未找到对应内容';
  if (has('not configured')) return '云端服务尚未配置';
  if (has('internal error')) return '云端服务出错了，请稍后再试';
  return english;
}
