// 云端 API 用的 HTTP 客户端。
//
// 背景：Dart 的 HttpClient 默认不读 Windows 的「系统代理」（Internet 设置里的
// ProxyEnable / ProxyServer），只认 HTTPS_PROXY / HTTP_PROXY 环境变量。很多机器上
// 直连 taildesk 域名会被 TLS reset（只有走系统代理才通），于是心跳、短 ID、登录
// 这些请求全部静默失败，心跳看起来就“停了”。
//
// 这里按顺序取代理：
//   1. 环境变量 HTTPS_PROXY / https_proxy / HTTP_PROXY / http_proxy
//   2. Windows 注册表 HKCU\...\Internet Settings 的 ProxyEnable=1 时的 ProxyServer
//      （支持 "host:port" 和 "http=...;https=..." 两种写法；socks= 不支持，忽略）
//   3. 都没有 → 直连
//
// 只在云端相关请求上使用；不影响其它网络功能。

import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

http.Client? _sharedClient;

/// 共享的云端 HTTP 客户端（懒加载，进程内复用连接池）。
http.Client get tailDeskCloudClient => _sharedClient ??= _buildCloudClient();

http.Client _buildCloudClient() {
  final inner = HttpClient();
  inner.findProxy = _findProxyForUri;
  inner.connectionTimeout = const Duration(seconds: 15);
  return IOClient(inner);
}

String? _envProxy() {
  for (final k in ['HTTPS_PROXY', 'https_proxy', 'HTTP_PROXY', 'http_proxy']) {
    final v = Platform.environment[k];
    if (v != null && v.trim().isNotEmpty) return v.trim();
  }
  return null;
}

String? _registryProxyRaw() {
  if (!Platform.isWindows) return null;
  try {
    final out = Process.runSync(
      'reg',
      [
        'query',
        r'HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings',
      ],
      stdoutEncoding: SystemEncoding(),
      stderrEncoding: SystemEncoding(),
    ).stdout.toString();
    final enable = RegExp(r'ProxyEnable\s+REG_DWORD\s+0x([0-9a-fA-F]+)')
        .firstMatch(out);
    if (enable == null || int.parse(enable.group(1)!, radix: 16) == 0) {
      return null;
    }
    final server =
        RegExp(r'ProxyServer\s+REG_SZ\s+(\S+)').firstMatch(out)?.group(1);
    if (server == null || server.trim().isEmpty) return null;
    return server.trim();
  } catch (_) {
    return null;
  }
}

/// 从 Windows 的 "127.0.0.1:7897" / "http=...;https=..." 写法里挑出 scheme 对应的代理。
String? _pickFromRaw(String raw, String scheme) {
  final s = raw.trim();
  if (s.isEmpty) return null;
  if (!s.contains('=')) return s; // host:port（含可能的 http:// 前缀）
  String? httpP;
  String? httpsP;
  for (final part in s.split(';')) {
    final i = part.indexOf('=');
    if (i <= 0) continue;
    final k = part.substring(0, i).trim().toLowerCase();
    final v = part.substring(i + 1).trim();
    if (v.isEmpty) continue;
    if (k == 'https') httpsP = v;
    if (k == 'http') httpP = v;
    // socks=... 不支持，忽略
  }
  return scheme == 'https' ? (httpsP ?? httpP) : (httpP ?? httpsP);
}

String _toProxyDirective(String proxy) {
  var p = proxy.trim();
  if (p.startsWith('http://')) p = p.substring(7);
  if (p.startsWith('https://')) p = p.substring(8);
  while (p.endsWith('/')) {
    p = p.substring(0, p.length - 1);
  }
  return 'PROXY $p';
}

String _findProxyForUri(Uri uri) {
  final raw = _envProxy() ?? _registryProxyRaw();
  if (raw == null || raw.isEmpty) return 'DIRECT';
  final picked = _pickFromRaw(raw, uri.scheme);
  if (picked == null || picked.isEmpty) return 'DIRECT';
  return _toProxyDirective(picked);
}
