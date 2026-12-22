import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:taildesk/desktop/host_only_mode.dart';

class TailDeskDeviceBg {
  TailDeskDeviceBg._();

  static final TailDeskDeviceBg instance = TailDeskDeviceBg._();

  static const String _subDir = 'device_wallpaper';
  static const String _aliasFileName = 'aliases.json';

  String? _dirPath;
  Map<String, String> _aliases = <String, String>{};
  Future<void>? _ready;
  final Map<String, _CachedBg> _memory = <String, _CachedBg>{};

  /// 把设备 id 转成安全的文件名。
  String sanitize(String id) {
    final s = id.trim().toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '_');
    final trimmed = s.length > 96 ? s.substring(0, 96) : s;
    return trimmed.replaceAll(RegExp(r'^_+|_+$'), '');
  }

  /// 解析缓存目录 + 短 ID 别名表（只做一次）。
  Future<void> ensureReady() {
    final pending = _ready;
    if (pending != null) return pending;
    final future = _init();
    _ready = future;
    return future;
  }

  Future<void> _init() async {
    try {
      final dir = await _resolveDir();
      _dirPath = dir.path;
      await dir.create(recursive: true);
      final aliasFile = File(p.join(dir.path, _aliasFileName));
      if (await aliasFile.exists()) {
        final decoded = jsonDecode(await aliasFile.readAsString());
        if (decoded is Map) {
          _aliases = decoded.map(
              (k, v) => MapEntry(k.toString(), v == null ? '' : '$v'));
        }
      }
    } catch (e) {
      debugPrint('device bg init failed: $e');
      _ready = null; // 允许下次重试
    }
  }

  Future<Directory> _resolveDir() async {
    if (Platform.isWindows) {
      // 仅被控便携版：缓存跟着 exe 走（<exe>\data\cache\device_wallpaper），
      // 不写 %APPDATA%，拔盘/拷文件夹时一起带走。
      final portable = _portableCacheDir();
      if (portable != null) return Directory(portable);
      // Windows 桌面端按约定放在 %APPDATA%\TailDesk\cache\device_wallpaper。
      final appData = Platform.environment['APPDATA'];
      if (appData != null && appData.isNotEmpty) {
        return Directory(p.join(appData, 'TailDesk', 'cache', _subDir));
      }
    }
    try {
      final support = await getApplicationSupportDirectory();
      return Directory(p.join(support.path, 'cache', _subDir));
    } catch (e) {
      debugPrint('device bg: app support dir unavailable: $e');
    }
    final home = Platform.environment['HOME'] ??
        Platform.environment['USERPROFILE'] ??
        Directory.systemTemp.path;
    return Directory(p.join(home, '.taildesk', 'cache', _subDir));
  }

  /// 仅被控便携版的缓存根目录；不是便携版时返回 null。
  String? _portableCacheDir() {
    if (!isHostOnlyMode) return null;
    try {
      final exe = Platform.resolvedExecutable.replaceAll('\\', '/');
      final dir = exe.substring(0, exe.lastIndexOf('/'));
      return p.join(dir, 'data', 'cache', _subDir);
    } catch (_) {
      return null;
    }
  }

  /// 9 位短 ID → 解析后的完整地址。短 ID 设备连接时 id 会变成 tc 地址，
  /// 记下这层映射，详情页（拿的还是短 ID）才能找到同一张背景。
  Future<void> rememberAddressAlias(String shortId, String address) async {
    final a = sanitize(shortId);
    final b = sanitize(address);
    if (a.isEmpty || b.isEmpty || a == b) return;
    await ensureReady();
    if (_dirPath == null) return;
    if (_aliases[a] == b) return;
    _aliases[a] = b;
    try {
      await File(p.join(_dirPath!, _aliasFileName))
          .writeAsString(jsonEncode(_aliases), flush: true);
    } catch (e) {
      debugPrint('device bg: write alias failed: $e');
    }
  }

  /// 同步拿缓存文件（服务还没 ready 时返回 null）。
  File? fileSync(String id) {
    final dir = _dirPath;
    if (dir == null) return null;
    var key = sanitize(id);
    if (key.isEmpty) return null;
    final alias = _aliases[key];
    if (alias != null && alias.isNotEmpty) key = alias;
    return File(p.join(dir, '$key.jpg'));
  }

  Future<File?> fileFor(String id) async {
    await ensureReady();
    return fileSync(id);
  }

  Future<bool> exists(String id) async {
    final file = fileSync(id) ?? await fileFor(id);
    if (file == null) return false;
    try {
      return await file.exists();
    } catch (_) {
      return false;
    }
  }

  /// 同步读缓存（服务未 ready 或没有缓存返回 null）。
  /// 每次都会 stat 一次文件：文件变了（例如刚被更新）就重新读。
  Uint8List? readBytesSync(String id) {
    final file = fileSync(id);
    if (file == null) return null;
    try {
      if (!file.existsSync()) {
        _memory.remove(id);
        return null;
      }
      final mtime = file.lastModifiedSync().millisecondsSinceEpoch;
      final cached = _memory[id];
      if (cached != null && cached.mtime == mtime) return cached.bytes;
      final bytes = file.readAsBytesSync();
      if (bytes.isEmpty) return null;
      _memory[id] = _CachedBg(mtime: mtime, bytes: bytes);
      return bytes;
    } catch (e) {
      debugPrint('device bg: read failed: $e');
      return null;
    }
  }

  Future<Uint8List?> readBytes(String id) async {
    await ensureReady();
    return readBytesSync(id);
  }

  /// 删除某台设备的背景缓存（详情页「更新 / 清除背景」用）。
  Future<void> remove(String id) async {
    final file = await fileFor(id);
    _memory.remove(id);
    if (file == null) return;
    try {
      if (await file.exists()) await file.delete();
    } catch (e) {
      debugPrint('device bg: delete failed: $e');
    }
  }

  Future<void> saveWallpaper(String id, String encoded) async {
    if (encoded.isEmpty || encoded.length > 256 * 1024) return;
    try {
      final bytes = base64Decode(encoded);
      final info = img.JpegDecoder().startDecode(bytes);
      if (info == null || info.width > 800 || info.height > 450) return;
      final file = await fileFor(id);
      if (file == null) return;
      await file.writeAsBytes(bytes, flush: true);
      _memory.remove(id);
    } catch (e) {
      debugPrint('device wallpaper: save failed: $e');
    }
  }
}

class _CachedBg {
  final int mtime;
  final Uint8List bytes;

  const _CachedBg({required this.mtime, required this.bytes});
}
