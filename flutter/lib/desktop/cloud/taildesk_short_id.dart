// TailDesk 短 ID 服务（单例 ChangeNotifier）：
//
//   * 本机短 ID：登录云端账号后，把本机 tailcat 地址（tc…）登记到云端，
//     换回 9 位数字短 ID，保存在本地选项 `taildesk-short-id`，供「本机被控」页展示。
//   * 解析短 ID：GET /api/shortid/resolve?id=xxxx，结果写入本地缓存
//     `taildesk-shortid-cache`（短 ID → 地址/名称/平台/时间），断网时优先用缓存直连。
//   * 云端返回的地址与本地缓存不一致时，用户确认后才更新缓存并连接。
//
// 云端接口（与 cloud/cf-worker 约定）：
//   POST {base}/api/shortid/claim   （需 Bearer token）
//        body {"address","name","platform"} → {"short_id":"541579947","address":"tc..."}
//   GET  {base}/api/shortid/resolve?id=541579947（公开）
//        → {"short_id","address","name","platform"}；400/404/429 等错误码。
//
// 失败策略：claim 静默重试（保留旧短 ID），resolve 给出中文原因供连接入口 toast。
import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import '../../common/taildesk_http.dart';

import '../../common/taildesk_short_id_format.dart';
import '../../models/platform_model.dart';
import 'taildesk_cloud_api.dart';

/// 本机短 ID 的本地选项 key（值为 9 位数字字符串）。
const String kTailDeskShortIdOption = 'taildesk-short-id';

/// 短 ID → 设备信息缓存（JSON）的本地选项 key。
const String kTailDeskShortIdCacheOption = 'taildesk-shortid-cache';

/// 解析失败文案：短 ID 不存在（404 / 200 但缺地址）。
const String kTailDeskShortIdNotFound = '该短 ID 不存在';

/// 解析失败文案：id 格式不合法（400）。
const String kTailDeskShortIdInvalid = '短 ID 格式不正确，应为 9 位数字';

/// 解析失败文案：触发限流（429）。
const String kTailDeskShortIdRateLimited = '查询短 ID 过于频繁，请稍后再试';

/// 解析失败文案：网络不可达 / 云端异常。
const String kTailDeskShortIdUnreachable =
    '无法连接云端解析短 ID，请改用对方的完整连接地址或配对码';

/// 缓存地址与云端最新地址不一致时的提示（TOFU）。
const String kTailDeskShortIdChanged = '该设备地址已变化，请确认后再连接';

/// 短 ID 解析结果：成功时 [address] 非空；失败时 [error] 为中文原因。
class TailDeskShortIdResolveResult {
  final String? address;
  final String? error;

  /// 云端返回的地址与本地缓存不同，等待用户确认。
  final bool addressChanged;

  /// 本次结果直接来自本地缓存。
  final bool fromCache;

  final String? name;
  final String? platform;

  const TailDeskShortIdResolveResult({
    this.address,
    this.error,
    this.addressChanged = false,
    this.fromCache = false,
    this.name,
    this.platform,
  });

  const TailDeskShortIdResolveResult.failure(String message)
      : address = null,
        error = message,
        addressChanged = false,
        fromCache = false,
        name = null,
        platform = null;

  bool get ok => address != null && address!.isNotEmpty && error == null;
}

class TailDeskShortId extends ChangeNotifier {
  TailDeskShortId._() {
    _attachCloudListener();
  }

  static final TailDeskShortId instance = TailDeskShortId._();

  static const Duration _requestTimeout = Duration(seconds: 8);

  /// 同一组（地址/账号/设备名/平台）领取失败后的最小重试间隔。
  static const Duration _retryMinInterval = Duration(seconds: 15);

  /// 领取成功后，同一组信息刷新 last_seen / 名称等的最小间隔。
  static const Duration _reclaimInterval = Duration(minutes: 5);

  String? _owner;
  String _shortId = '';

  String? _cacheBase;

  /// 缓存结构：`{shortId: {address, name, platform, ts}}`。
  final Map<String, Map<String, dynamic>> _cache = {};
  final Map<String, Future<TailDeskShortIdResolveResult>> _inflight = {};

  bool _claiming = false;
  bool _claimBusy = false;
  String _lastClaimAttemptKey = '';
  int _lastClaimAttemptAtMs = 0;
  bool _lastClaimSucceeded = false;
  int _lastClaimOkAtMs = 0;

  bool _cloudAttached = false;

  // ------------------------------------------------------------ 只读状态

  /// 本机已保存的 9 位短 ID；尚未分配时为空串。
  String get shortId {
    final cloud = TailDeskCloudApi.instance;
    if (!cloud.isLoggedIn) return '';
    final owner = _ownerKey;
    if (_owner != owner) {
      _owner = owner;
      _shortId = extractTailDeskShortId(_readOption(owner)) ?? '';
    }
    return _shortId;
  }

  /// 是否已登录云端账号（用于被控页显示「登录后自动获取」提示）。
  bool get loggedIn => TailDeskCloudApi.instance.isLoggedIn;

  /// 是否正在向云端领取短 ID。
  bool get claiming => _claiming;

  /// 展示用分组：`541579947` → `541 579 947`。
  static String format(String shortId) => formatTailDeskShortId(shortId);

  /// 输入是否为 9 位短 ID（可带空格 / 连字符）。
  static bool looksLikeShortId(String raw) => looksLikeTailDeskShortId(raw);

  /// 本地缓存里的地址（没有缓存返回空串）。
  String cachedAddress(String rawId) {
    final id = extractTailDeskShortId(rawId);
    if (id == null) return '';
    _loadCache();
    final entry = _cache[id];
    return entry == null ? '' : _asString(entry['address']).trim();
  }

  // ------------------------------------------------------------ 本地选项

  String _readOption(String key) {
    try {
      return bind.mainGetLocalOption(key: key);
    } catch (_) {
      return '';
    }
  }

  String get _ownerKey {
    final cloud = TailDeskCloudApi.instance;
    final scope = jsonEncode([cloud.baseUrlSync, cloud.usernameSync]);
    return '$kTailDeskShortIdOption-${base64Url.encode(utf8.encode(scope))}';
  }

  String _cacheKey(String base) =>
      '$kTailDeskShortIdCacheOption-${base64Url.encode(utf8.encode(base))}';

  void _loadCache() {
    final base = TailDeskCloudApi.instance.baseUrlSync;
    if (_cacheBase == base) return;
    _cacheBase = base;
    _cache.clear();
    final raw = _readOption(_cacheKey(base)).trim();
    if (raw.isEmpty) return;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      decoded.forEach((key, value) {
        final id = extractTailDeskShortId(key.toString());
        if (id == null || value is! Map) return;
        final entry = Map<String, dynamic>.from(value);
        final address = _asString(entry['address']).trim();
        if (address.isEmpty) return;
        _cache[id] = <String, dynamic>{
          'address': address,
          'name': _asString(entry['name']),
          'platform': _asString(entry['platform']),
          'ts': entry['ts'] is num ? (entry['ts'] as num).toInt() : 0,
        };
      });
    } catch (_) {
      // 缓存损坏就当没有缓存，不阻塞连接。
    }
  }

  Future<void> _saveShortId(String shortId) async {
    _shortId = shortId;
    _owner = _ownerKey;
    try {
      await bind.mainSetLocalOption(key: _owner!, value: shortId);
    } catch (_) {
      // 本地写入失败时至少保留内存值。
    }
  }

  Future<void> _persistCache() async {
    try {
      await bind.mainSetLocalOption(
          key: _cacheKey(_cacheBase!), value: jsonEncode(_cache));
    } catch (_) {
      // 本地写入失败不影响本次解析结果。
    }
  }

  void _putCache(
    String id, {
    required String address,
    required String name,
    required String platform,
  }) {
    _loadCache();
    _cache[id] = <String, dynamic>{
      'address': address,
      'name': name,
      'platform': platform,
      'ts': DateTime.now().millisecondsSinceEpoch,
    };
  }

  // ------------------------------------------------------------ 领取本机短 ID

  void _attachCloudListener() {
    if (_cloudAttached) return;
    _cloudAttached = true;
    TailDeskCloudApi.instance.addListener(_onCloudChanged);
  }

  void _onCloudChanged() {
    // 登录 / 退出 / 切换账号 / 切换服务器都会通知：界面先刷新提示文案，
    // 已登录时再尝试领取（ensureClaimed 自己会按登录态 / 地址 / token 节流）。
    notifyListeners();
    if (TailDeskCloudApi.instance.isLoggedIn) {
      unawaited(ensureClaimed());
    }
  }

  String _deviceName() {
    try {
      final host = Platform.localHostname.trim();
      if (host.isNotEmpty) return host;
    } catch (_) {}
    return 'TailDesk';
  }

  String _platformName() {
    var os = '';
    try {
      os = Platform.operatingSystem.toLowerCase();
    } catch (_) {}
    if (os.startsWith('mac') || os == 'ios') return 'macos';
    if (os == 'windows' || os == 'android' || os == 'linux') return os;
    return os.isEmpty ? 'linux' : os;
  }

  /// 向云端登记本机 tc 地址并领取 9 位短 ID（幂等）。
  ///
  /// 未登录、本机还没有 tailcat 地址时直接返回；网络 / 云端失败静默保留旧值，
  /// 绝不向 UI 抛异常。重复调用会按 token / 地址 / 失败间隔节流，可安全放到
  /// 启动流程或被控页每秒轮询里。
  Future<void> ensureClaimed({bool force = false}) async {
    final cloud = TailDeskCloudApi.instance;
    if (!cloud.isLoggedIn) return;
    if (_claimBusy) return;
    final owner = _ownerKey;
    final token = cloud.tokenSync ?? '';
    if (token.isEmpty) return;
    var base = cloud.baseUrlSync;
    while (base.endsWith('/')) {
      base = base.substring(0, base.length - 1);
    }
    if (base.isEmpty) return;
    // 同步占位：从读取地址到请求结束前，阻止启动钩子 / 页面轮询 / 云端监听
    // 三方并发触发重复 claim。
    _claimBusy = true;
    try {
      var address = '';
      try {
        address = (await bind.mainGetOption(key: 'tailcat-addr')).trim();
      } catch (_) {
        return;
      }
      if (address.isEmpty) return;

      final name = _deviceName();
      final platform = _platformName();
      final now = DateTime.now().millisecondsSinceEpoch;
      final key = '$base|$token|$address|$name|$platform';
      final changed = key != _lastClaimAttemptKey;
      if (!force && !changed) {
        if (_lastClaimSucceeded) {
          // 信息没变：成功领取后 5 分钟内不重复请求（避免每秒轮询刷云端）。
          if (shortId.isNotEmpty &&
              now - _lastClaimOkAtMs < _reclaimInterval.inMilliseconds) {
            return;
          }
        } else if (now - _lastClaimAttemptAtMs <
            _retryMinInterval.inMilliseconds) {
          // 上次失败（网络 / 云端不可达）：至少隔 15 秒再试。
          return;
        }
      }

      _lastClaimAttemptKey = key;
      _lastClaimAttemptAtMs = now;
      _claiming = true;
      notifyListeners();
      try {
        final response = await tailDeskCloudClient
            .post(
              Uri.parse('$base/api/shortid/claim'),
              headers: <String, String>{
                'Accept': 'application/json',
                'Content-Type': 'application/json; charset=utf-8',
                'Authorization': 'Bearer $token',
              },
              body: jsonEncode(<String, String>{
                'address': address,
                'name': name,
                'platform': platform,
              }),
            )
            .timeout(_requestTimeout);
        if (response.statusCode != 200) {
          _lastClaimSucceeded = false;
          debugPrint('shortid claim failed: HTTP ${response.statusCode}');
          return;
        }
        final data = _decodeMap(response);
        final sid = extractTailDeskShortId(_asString(data['short_id']));
        if (sid == null) {
          _lastClaimSucceeded = false;
          debugPrint('shortid claim failed: bad short_id payload');
          return;
        }
        final remoteAddress = _asString(data['address']).trim();
        final effectiveAddress =
            remoteAddress.isNotEmpty ? remoteAddress : address;
        if (owner != _ownerKey || token != cloud.tokenSync) return;
        await _saveShortId(sid);
        if (owner != _ownerKey || token != cloud.tokenSync) return;
        _putCache(
          sid,
          address: effectiveAddress,
          name: name,
          platform: platform,
        );
        await _persistCache();
        _lastClaimSucceeded = true;
        _lastClaimOkAtMs = DateTime.now().millisecondsSinceEpoch;
        // 即便短 ID 没变也通知（名称/平台可能已更新）。
        notifyListeners();
      } on TimeoutException {
        _lastClaimSucceeded = false;
        debugPrint('shortid claim failed: timeout');
      } catch (e) {
        _lastClaimSucceeded = false;
        debugPrint('shortid claim failed: $e');
      } finally {
        _claiming = false;
        notifyListeners();
      }
    } finally {
      _claimBusy = false;
    }
  }

  // ------------------------------------------------------------ 解析短 ID

  /// 在线核对地址。仅在服务器不可达时使用同一服务器的缓存。
  Future<TailDeskShortIdResolveResult> resolve(
    String rawId, {
    bool forceRefresh = false,
  }) {
    final id = extractTailDeskShortId(rawId);
    if (id == null) {
      return Future<TailDeskShortIdResolveResult>.value(
        const TailDeskShortIdResolveResult.failure(kTailDeskShortIdInvalid),
      );
    }
    _loadCache();
    final cached = _cache[id];
    final cachedAddress = cached == null ? '' : _asString(cached['address']).trim();
    final base = _cacheBase;
    final request = jsonEncode([base, id, forceRefresh]);
    final existing = _inflight[request];
    if (existing != null) return existing;
    final future = () async {
      final remote = await _fetchRemote(id);
      if (base != TailDeskCloudApi.instance.baseUrlSync) {
        return const TailDeskShortIdResolveResult.failure('云服务器已切换，请重新连接');
      }
      if (!forceRefresh && cachedAddress.isNotEmpty &&
          remote.error == kTailDeskShortIdUnreachable) {
        return TailDeskShortIdResolveResult(
          address: cachedAddress, fromCache: true,
          name: _asString(cached?['name']), platform: _asString(cached?['platform']),
        );
      }
      if (!remote.ok || remote.address == null) return remote;
      if (cachedAddress.isNotEmpty && cachedAddress != remote.address) {
        return TailDeskShortIdResolveResult(
          address: remote.address, addressChanged: true,
          name: remote.name, platform: remote.platform,
        );
      }
      if (cachedAddress.isEmpty) await _storeResolved(id, remote);
      return remote;
    }();
    _inflight[request] = future;
    return future.whenComplete(() {
      _inflight.remove(request);
    });
  }

  Future<TailDeskShortIdResolveResult?> resolveForConnection(
      BuildContext context, String id) async {
    final base = TailDeskCloudApi.instance.baseUrlSync;
    final result = await resolve(id);
    if (!context.mounted || base != TailDeskCloudApi.instance.baseUrlSync) return null;
    if (!result.addressChanged) return result;
    final previous = cachedAddress(id);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text(kTailDeskShortIdChanged),
        scrollable: true,
        content: SelectableText('请与对方核对短 ID $id 对应的新地址。\n\n原地址：$previous\n\n新地址：${result.address}'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('确认并连接')),
        ],
      ),
    );
    if (confirmed != true || base != TailDeskCloudApi.instance.baseUrlSync ||
        previous != cachedAddress(id)) return null;
    await _storeResolved(id, result);
    return base == TailDeskCloudApi.instance.baseUrlSync ? result : null;
  }

  Future<void> _storeResolved(String id, TailDeskShortIdResolveResult result) async {
    _putCache(id, address: result.address!, name: result.name ?? '',
        platform: result.platform ?? '');
    await _persistCache();
  }

  Future<TailDeskShortIdResolveResult> _fetchRemote(String id) async {
    var base = TailDeskCloudApi.instance.baseUrlSync;
    while (base.endsWith('/')) {
      base = base.substring(0, base.length - 1);
    }
    if (base.isEmpty) {
      return const TailDeskShortIdResolveResult.failure(
          kTailDeskShortIdUnreachable);
    }
    Uri uri;
    try {
      uri = Uri.parse('$base/api/shortid/resolve')
          .replace(queryParameters: <String, String>{'id': id});
    } catch (_) {
      return const TailDeskShortIdResolveResult.failure(
          kTailDeskShortIdUnreachable);
    }
    http.Response response;
    try {
          response = await tailDeskCloudClient.get(
        uri,
        headers: const <String, String>{'Accept': 'application/json'},
      ).timeout(_requestTimeout);
    } catch (e) {
      debugPrint('shortid resolve failed: $e');
      return const TailDeskShortIdResolveResult.failure(
          kTailDeskShortIdUnreachable);
    }
    final code = response.statusCode;
    if (code == 200) {
      final data = _decodeMap(response);
      final address = _asString(data['address']).trim();
      if (address.isEmpty) {
        return const TailDeskShortIdResolveResult.failure(
            kTailDeskShortIdNotFound);
      }
      return TailDeskShortIdResolveResult(
        address: address,
        name: _asString(data['name']),
        platform: _asString(data['platform']),
      );
    }
    if (code == 400) {
      return const TailDeskShortIdResolveResult.failure(kTailDeskShortIdInvalid);
    }
    if (code == 404) {
      return const TailDeskShortIdResolveResult.failure(kTailDeskShortIdNotFound);
    }
    if (code == 429) {
      return const TailDeskShortIdResolveResult.failure(
          kTailDeskShortIdRateLimited);
    }
    debugPrint('shortid resolve failed: HTTP $code');
    return const TailDeskShortIdResolveResult.failure(kTailDeskShortIdUnreachable);
  }

  // ------------------------------------------------------------ 测试辅助

  /// 仅测试用：清空内存态（模拟重新启动后从本地选项加载）。
  @visibleForTesting
  void resetForTesting() {
    _owner = null;
    _shortId = '';
    _cacheBase = null;
    _cache.clear();
    _inflight.clear();
    _lastClaimAttemptKey = '';
    _lastClaimAttemptAtMs = 0;
    _lastClaimSucceeded = false;
    _lastClaimOkAtMs = 0;
    _claiming = false;
    _claimBusy = false;
  }
}

Map<String, dynamic> _decodeMap(http.Response response) {
  if (response.bodyBytes.isEmpty) return <String, dynamic>{};
  try {
    final decoded = jsonDecode(
        utf8.decode(response.bodyBytes, allowMalformed: true));
    return decoded is Map
        ? Map<String, dynamic>.from(decoded)
        : <String, dynamic>{};
  } catch (_) {
    return <String, dynamic>{};
  }
}

String _asString(dynamic value) => value == null ? '' : value.toString();
