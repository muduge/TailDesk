import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:taildesk/desktop/host_only_mode.dart';

/// 设备背景缓存（TailDesk「设备详情」页的大预览背景）。
///
/// 目标：背景不再是固定的 Windows 壁纸，而是**每台被控机自己的桌面画面**，
/// 一眼就能分辨是哪台机器。
///
/// 规则：
/// * 只取第一次：该设备第一次连接成功（收到首帧画面）后抓一帧，压成 jpg 存本地；
///   之后有缓存就不再覆盖（用户可在详情页「更多」里手动清除后重新截取）。
/// * 拿不到就静默回退：未连接、截图失败、画面全黑（纹理还没画出来）都不写缓存，
///   详情页继续用原来的回退背景（Windows 用 assets/connect_bg.jpg，其它平台用渐变）。
///
/// 缓存位置：
/// * Windows：`%APPDATA%\TailDesk\cache\device_bg\<设备 id>.jpg`
/// * 其它平台：应用支持目录下的 `cache/device_bg/<设备 id>.jpg`
///   （Android/iOS 在沙箱里；macOS/Linux 退回用户主目录下的 `.taildesk/cache`）
///
/// 文件名：设备 id 里的非字母数字统一换成 `_`（tc 地址、IP:port、9 位短 ID 都能用）。
class TailDeskDeviceBg {
  TailDeskDeviceBg._();

  static final TailDeskDeviceBg instance = TailDeskDeviceBg._();

  /// 缩略图上限（够 250px 高的预览用，又不至于把缓存堆得很大）。
  static const int maxWidth = 960;
  static const int maxHeight = 540;
  static const int jpegQuality = 82;

  static const String _subDir = 'device_bg';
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
      // 仅被控便携版：缓存跟着 exe 走（<exe>\data\cache\device_bg），
      // 不写 %APPDATA%，拔盘/拷文件夹时一起带走。
      final portable = _portableCacheDir();
      if (portable != null) return Directory(portable);
      // Windows 桌面端按约定放在 %APPDATA%\TailDesk\cache\device_bg。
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
  /// 每次都会 stat 一次文件：文件变了（例如刚被重新截取）就重新读。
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

  /// 删除某台设备的背景缓存（详情页「重新截取 / 清除背景」用）。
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

  /// 在会话窗口里抓一帧作为该设备的背景。
  ///
  /// [id] 用会话的对端 id（[RemotePage.id]），[boundaryKey] 是包住远端画面
  /// （Texture）的 [RepaintBoundary] 的 key。已有缓存时直接返回，不覆盖。
  Future<void> captureFirstFrame({
    required String id,
    required GlobalKey boundaryKey,
    int attempts = 4,
  }) async {
    if (id.isEmpty) return;
    try {
      await ensureReady();
      // 只取第一次：已经有缓存就不再截。
      if (await exists(id)) return;
      for (var i = 0; i < attempts; i++) {
        // 首帧回调时纹理可能还没真正画出来，稍等一下再抓，避免抓到空帧。
        await Future.delayed(Duration(milliseconds: i == 0 ? 900 : 1200));
        final ok = await _captureFromBoundary(id, boundaryKey);
        if (ok) {
          debugPrint('device bg: captured for $id');
          return;
        }
      }
    } catch (e) {
      debugPrint('device bg: capture skipped: $e');
    }
  }

  Future<bool> _captureFromBoundary(String id, GlobalKey boundaryKey) async {
    final ctx = boundaryKey.currentContext;
    if (ctx == null) return false;
    final ro = ctx.findRenderObject();
    if (ro is! RenderRepaintBoundary) return false;
    if (ro.size.isEmpty || ro.size.width < 32 || ro.size.height < 32) {
      return false;
    }
    if (ro.debugNeedsPaint) return false;
    ui.Image? image;
    try {
      image = await ro.toImage(pixelRatio: 1.0);
    } catch (e) {
      debugPrint('device bg: toImage failed: $e');
      return false;
    }
    try {
      return await saveJpegFromImage(id, image);
    } catch (e) {
      debugPrint('device bg: save failed: $e');
      return false;
    } finally {
      image.dispose();
    }
  }

  /// 把一帧画面缩成缩略图并写成 jpg。画面几乎全同色（多半是纹理没画出来的空帧）
  /// 时不写，返回 false，让调用方继续用回退背景。
  Future<bool> saveJpegFromImage(String id, ui.Image image) async {
    if (image.width <= 1 || image.height <= 1) return false;
    final raw = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (raw == null) return false;
    final src = img.Image.fromBytes(
      width: image.width,
      height: image.height,
      bytes: raw.buffer,
      bytesOffset: raw.offsetInBytes,
      numChannels: 4,
      order: img.ChannelOrder.rgba,
    );
    if (_looksBlank(src)) return false;
    final thumb = _fitWithin(src, maxWidth, maxHeight);
    final jpg = img.encodeJpg(thumb, quality: jpegQuality);
    if (jpg.isEmpty) return false;
    final file = await fileFor(id);
    if (file == null) return false;
    await file.parent.create(recursive: true);
    await file.writeAsBytes(jpg, flush: true);
    _memory.remove(id);
    return true;
  }

  img.Image _fitWithin(img.Image src, int maxW, int maxH) {
    if (src.width <= maxW && src.height <= maxH) return src;
    final scale = math.min(maxW / src.width, maxH / src.height);
    final w = math.max(1, (src.width * scale).round());
    final h = math.max(1, (src.height * scale).round());
    return img.copyResize(src,
        width: w, height: h, interpolation: img.Interpolation.average);
  }

  /// 抽稀到 24x14 看亮度极差：全黑 / 全白的空帧直接判为失败。
  bool _looksBlank(img.Image src) {
    final probe = img.copyResize(src,
        width: 24, height: 14, interpolation: img.Interpolation.average);
    var minL = 255.0;
    var maxL = 0.0;
    for (var y = 0; y < probe.height; y++) {
      for (var x = 0; x < probe.width; x++) {
        final px = probe.getPixel(x, y);
        final l = px.r * 0.299 + px.g * 0.587 + px.b * 0.114;
        if (l < minL) minL = l.toDouble();
        if (l > maxL) maxL = l.toDouble();
      }
    }
    return (maxL - minL) < 4.0;
  }
}

class _CachedBg {
  final int mtime;
  final Uint8List bytes;

  const _CachedBg({required this.mtime, required this.bytes});
}
