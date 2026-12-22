import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:taildesk/desktop/cloud/taildesk_short_id.dart';
import 'package:taildesk/generated_bridge.dart';
import 'package:taildesk/models/platform_model.dart';

final _tcAddress = 'tc${'a' * 46}';
final _tcAddress2 = 'tc${'b' * 46}';
const _sid = '541579947';

class _ShortIdBinding extends Fake implements TaildeskImpl {
  final Map<String, String> local = {};
  final Map<String, String> options = {};
  int setLocalCalls = 0;

  @override
  String mainGetLocalOption({required String key, dynamic hint}) =>
      local[key] ?? '';

  @override
  Future<void> mainSetLocalOption(
      {required String key, required String value, dynamic hint}) async {
    setLocalCalls++;
    local[key] = value;
  }

  @override
  Future<String> mainGetOption({required String key, dynamic hint}) async =>
      options[key] ?? '';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // flutter_test 默认用 mock HttpClient 拦截所有网络（统一返回 400）；
  // 这里要连本机 127.0.0.1 的临时 mock HTTP 服务，所以恢复真实 HttpClient。
  HttpOverrides.global = null;

  late _ShortIdBinding binding;
  late HttpServer server;
  late Future<void> Function(HttpRequest request) onRequest;

  void json(HttpRequest request, int status, Object body) {
    request.response.statusCode = status;
    request.response.headers.contentType = ContentType.json;
    request.response.write(jsonEncode(body));
  }

  void respondResolve(Map<String, Object?> Function(String id) build) {
    onRequest = (request) async {
      if (request.uri.path != '/api/shortid/resolve') {
        json(request, 404, {'error': 'not found'});
      } else {
        final id = request.uri.queryParameters['id'] ?? '';
        final body = build(id);
        json(request, body['status'] as int? ?? 200, body);
      }
      await request.response.close();
    };
  }

  setUp(() async {
    binding = _ShortIdBinding();
    platformFFI.setBindingForTesting(binding);
    TailDeskShortId.instance.resetForTesting();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    onRequest = (request) async {
      json(request, 404, {'error': 'not found'});
      await request.response.close();
    };
    server.listen((request) async {
      try {
        await onRequest(request);
      } catch (_) {
        try {
          request.response.statusCode = 500;
          await request.response.close();
        } catch (_) {}
      }
    });
    // 末尾故意带 /，验证客户端会 trim。
    binding.local['taildesk-cloud-url'] = 'http://127.0.0.1:${server.port}/';
  });

  tearDown(() async {
    await server.close(force: true);
    TailDeskShortId.instance.resetForTesting();
  });

  test('resolve 200 写入缓存；重启后断网仍返回缓存地址', () async {
    respondResolve((id) => {
          'short_id': id,
          'address': _tcAddress,
          'name': 'PC-A',
          'platform': 'windows',
        });
    final first = await TailDeskShortId.instance.resolve('541 579 947');
    expect(first.ok, isTrue);
    expect(first.address, _tcAddress);
    expect(first.fromCache, isFalse);
    expect(TailDeskShortId.instance.cachedAddress(_sid), _tcAddress);

    // 模拟 App 重启：清内存，只保留本地选项；随后云端失败也应回退缓存。
    TailDeskShortId.instance.resetForTesting();
    respondResolve((id) => {'status': 503, 'error': 'unavailable'});
    final second = await TailDeskShortId.instance.resolve(_sid);
    expect(second.ok, isTrue);
    expect(second.fromCache, isTrue);
    expect(second.address, _tcAddress);
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(TailDeskShortId.instance.cachedAddress(_sid), _tcAddress);
  });

  test('resolve 404 / 400 / 429 / 网络失败给出对应中文错误', () async {
    respondResolve((id) => {'status': 404, 'error': 'short id not found'});
    var result = await TailDeskShortId.instance.resolve('111222333');
    expect(result.ok, isFalse);
    expect(result.error, kTailDeskShortIdNotFound);

    respondResolve((id) => {'status': 400, 'error': 'invalid id'});
    result = await TailDeskShortId.instance.resolve('222333444');
    expect(result.ok, isFalse);
    expect(result.error, kTailDeskShortIdInvalid);

    respondResolve((id) => {'status': 429, 'error': 'rate limited'});
    result = await TailDeskShortId.instance.resolve('333444555');
    expect(result.ok, isFalse);
    expect(result.error, kTailDeskShortIdRateLimited);

    // 指向一个没有监听的端口，模拟网络不可达（连接被拒绝）。
    binding.local['taildesk-cloud-url'] = 'http://127.0.0.1:1';
    result = await TailDeskShortId.instance.resolve('444555666');
    expect(result.ok, isFalse);
    expect(result.error, kTailDeskShortIdUnreachable);
  });

  test('云端地址与缓存不同：未确认前保留原地址', () async {
    var address = _tcAddress;
    respondResolve((id) => {
          'short_id': id,
          'address': address,
          'name': 'PC-A',
          'platform': 'windows',
        });
    final first = await TailDeskShortId.instance.resolve('555666777');
    expect(first.address, _tcAddress);
    expect(first.addressChanged, isFalse);

    address = _tcAddress2;
    final forced =
        await TailDeskShortId.instance.resolve('555666777', forceRefresh: true);
    expect(forced.ok, isTrue);
    expect(forced.address, _tcAddress2);
    expect(forced.addressChanged, isTrue);
    expect(TailDeskShortId.instance.cachedAddress('555666777'), _tcAddress);
  });

  test('切换服务器后不得使用旧地址，包括重启和断网时', () async {
    respondResolve((id) => {'address': _tcAddress});
    final service = TailDeskShortId.instance;
    await service.resolve(_sid);
    final original = binding.local['taildesk-cloud-url']!;
    binding.local['taildesk-cloud-url'] = '${original}other';
    expect(service.cachedAddress(_sid), isEmpty);
    service.resetForTesting();
    expect(service.cachedAddress(_sid), isEmpty);
    onRequest = (request) async {
      json(request, 200, {'address': _tcAddress2});
      await request.response.close();
    };
    expect((await service.resolve(_sid)).address, _tcAddress2);
    binding.local['taildesk-cloud-url'] = original;
    expect(service.cachedAddress(_sid), _tcAddress);
  });

  test('正常连接也必须在使用新地址前确认', () async {
    respondResolve((id) => {'address': _tcAddress});
    final service = TailDeskShortId.instance;
    await service.resolve(_sid);
    respondResolve((id) => {'address': _tcAddress2});
    final hit = await service.resolve(_sid);
    expect(hit.addressChanged, isTrue);
    expect(hit.address, _tcAddress2);
    expect(service.cachedAddress(_sid), _tcAddress);
  });

  test('未登录不 claim；登录后 claim 使用 Bearer 并保存短 ID，重复调用节流', () async {
    var claimCalls = 0;
    Map<String, dynamic>? lastBody;
    String? lastAuth;
    onRequest = (request) async {
      if (request.uri.path != '/api/shortid/claim' ||
          request.method != 'POST') {
        json(request, 404, {'error': 'not found'});
        await request.response.close();
        return;
      }
      claimCalls++;
      lastAuth = request.headers.value('authorization');
      lastBody = jsonDecode(await utf8.decoder.bind(request).join())
          as Map<String, dynamic>;
      json(request, 200, {'short_id': _sid, 'address': _tcAddress});
      await request.response.close();
    };
    binding.options['tailcat-addr'] = _tcAddress;

    // 未登录：不请求、不报错、短 ID 为空。
    await TailDeskShortId.instance.ensureClaimed();
    expect(claimCalls, 0);
    expect(TailDeskShortId.instance.shortId, '');

    // 登录态：带 Bearer token，body 含 address/name/platform。
    binding.local['taildesk-cloud-token'] = 'tok_test_123';
    await TailDeskShortId.instance.ensureClaimed();
    expect(claimCalls, 1);
    expect(lastAuth, 'Bearer tok_test_123');
    expect(lastBody?['address'], _tcAddress);
    expect((lastBody?['name'] as String?)?.isNotEmpty, isTrue);
    expect(
      lastBody?['platform'],
      anyOf('windows', 'android', 'linux', 'macos'),
    );
    expect(TailDeskShortId.instance.shortId, _sid);
    expect(TailDeskShortId.format(_sid), '541 579 947');
    expect(TailDeskShortId.instance.cachedAddress(_sid), _tcAddress);

    // 信息没变：节流，不重复请求。
    await TailDeskShortId.instance.ensureClaimed();
    expect(claimCalls, 1);

    // 本机地址变化（重置地址后）：重新 claim。
    binding.options['tailcat-addr'] = _tcAddress2;
    await TailDeskShortId.instance.ensureClaimed();
    expect(claimCalls, 2);
    expect(lastBody?['address'], _tcAddress2);
  });

  test('claim 云端失败静默保留旧短 ID，不影响后续 resolve', () async {
    onRequest = (request) async {
      json(request, 200, {'short_id': _sid, 'address': _tcAddress});
      await request.response.close();
    };
    binding.local['taildesk-cloud-user'] = 'user-a';
    binding.local['taildesk-cloud-token'] = 'tok_test_123';
    binding.options['tailcat-addr'] = _tcAddress;
    await TailDeskShortId.instance.ensureClaimed();
    TailDeskShortId.instance.resetForTesting();
    expect(TailDeskShortId.instance.shortId, _sid);

    respondResolve((id) => {'status': 500, 'error': 'internal error'});
    // 让 claim 也走 500。
    onRequest = (request) async {
      json(request, 500, {'error': 'internal error'});
      await request.response.close();
    };
    await TailDeskShortId.instance.ensureClaimed();
    expect(TailDeskShortId.instance.shortId, _sid);
    binding.local['taildesk-cloud-user'] = 'user-b';
    binding.local['taildesk-cloud-token'] = 'second';
    expect(TailDeskShortId.instance.shortId, isEmpty);
    await TailDeskShortId.instance.ensureClaimed();
    expect(TailDeskShortId.instance.shortId, isEmpty);
  });
}
