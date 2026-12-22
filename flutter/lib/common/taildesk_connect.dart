import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge.dart';

import '../common.dart';
import '../consts.dart';
import '../desktop/cloud/taildesk_short_id.dart';
import '../models/platform_model.dart';
import '../utils/multi_window_manager.dart';
import 'taildesk_connect_target.dart';
import 'taildesk_device_bg.dart';
export 'taildesk_connect_target.dart' show kTailDeskCompatEnableWarning;
import 'taildesk_connection_record.dart';
import 'taildesk_pairing.dart';
import 'taildesk_qr_file.dart';
import 'taildesk_qr_image.dart';
import 'taildesk_short_id_format.dart';

const kTailDeskRecordsOption = 'taildesk-connection-records';
String? _tailDeskRecordsRaw;

void ensureTailDeskRecordsLoaded() {
  String raw;
  try {
    raw = bind.mainGetLocalOption(key: kTailDeskRecordsOption);
  } catch (_) {
    return;
  }
  if (raw == _tailDeskRecordsRaw) return;
  _tailDeskRecordsRaw = raw;
  if (raw.isEmpty) return;
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! Map) return;
    tailDeskConnectionRecords.replaceWith(
      TailDeskConnectionRecordStore.fromJson(
          Map<String, dynamic>.from(decoded)),
    );
  } catch (_) {}
}

Future<void> persistTailDeskRecords() async {
  final raw = jsonEncode(tailDeskConnectionRecords.toJson());
  _tailDeskRecordsRaw = raw;
  try {
    await bind.mainSetLocalOption(key: kTailDeskRecordsOption, value: raw);
  } catch (_) {}
}

List<String> tailDeskVisibleRecentIds(Iterable<String> ids) {
  ensureTailDeskRecordsLoaded();
  return tailDeskPreferredRecentIds(
    ids,
    currentAddress: (id) => tailDeskConnectionRecords.get(id)?.address,
  );
}

class TailDeskLanDevice {
  final String name;
  final String ip;
  final String address;
  final String protocol;
  final String platform;

  const TailDeskLanDevice({
    required this.name,
    required this.ip,
    required this.address,
    required this.protocol,
    this.platform = '',
  });

  bool get encrypted => protocol != 'rustdesk';

  bool get showsTerminal => platform != kPeerPlatformAndroid;

  factory TailDeskLanDevice.fromJson(Map<String, dynamic> json) {
    return TailDeskLanDevice(
      name: json['name'] as String? ?? '',
      ip: json['ip'] as String? ?? '',
      address: json['address'] as String? ?? '',
      protocol: json['protocol'] as String? ?? 'taildesk',
      platform: json['platform'] as String? ?? '',
    );
  }
}

class TailDeskLanDirectory extends ChangeNotifier {
  TailDeskLanDirectory._();
  static final instance = TailDeskLanDirectory._();

  List<TailDeskLanDevice> devices = [];
  bool searching = true;
  Timer? _timer;
  int _users = 0;
  bool _loading = false;

  void retain() {
    _users++;
    if (_timer == null) {
      _poll();
      _timer = Timer.periodic(const Duration(seconds: 3), (_) => _poll());
    }
  }

  void release() {
    if (_users > 0) _users--;
    if (_users == 0) {
      _timer?.cancel();
      _timer = null;
    }
  }

  TailDeskLanDevice? match(String peerId) {
    for (final device in devices) {
      if (device.address.isNotEmpty && device.address == peerId) return device;
      if (device.ip.isNotEmpty &&
          (device.ip == peerId || peerId.startsWith('${device.ip}:'))) {
        return device;
      }
      final ip = tailDeskLanIp(peerId);
      if (ip != null && ip == device.ip) return device;
    }
    return null;
  }

  Future<void> _poll() async {
    if (_loading) return;
    _loading = true;
    try {
      final json = await bind.mainGetOption(key: 'taildesk-lan-peers');
      final decoded = json.isEmpty ? <dynamic>[] : jsonDecode(json) as List<dynamic>;
      final next = <TailDeskLanDevice>[];
      for (final item in decoded) {
        if (item is Map) {
          next.add(TailDeskLanDevice.fromJson(Map<String, dynamic>.from(item)));
        }
      }
      devices = next;
      searching = next.isEmpty;
    } catch (_) {
      searching = devices.isEmpty;
    } finally {
      _loading = false;
      notifyListeners();
    }
  }
}

Future<void> prepareTailDeskRecord(TailDeskConnectTarget target) async {
  if (!target.ok) return;
  ensureTailDeskRecordsLoaded();
  if (target.alias != null && target.alias!.isNotEmpty) {
    await bind.mainSetPeerAlias(id: target.id, alias: target.alias!);
  }
  await bind.mainSetPeerOption(id: target.id, key: kTailDeskHideRecent, value: '');
  try {
    tailDeskConnectionRecords.upsert(TailDeskConnectEvent(
      address: target.id,
      alias: target.alias ?? '',
      password: target.password ?? '',
      rememberPassword: false,
      connectedAtMillis: DateTime.now().millisecondsSinceEpoch,
    ));
  } on FormatException {
    return;
  }
  await persistTailDeskRecords();
}

Future<void> connectTailDeskTarget(
  BuildContext context,
  TailDeskConnectTarget target, {
  bool isFileTransfer = false,
  bool isViewCamera = false,
  bool isTerminal = false,
  bool isTcpTunneling = false,
  bool viewOnly = false,
}) async {
  if (target.error != null || target.id.isEmpty) {
    _showConnectError(context, translate(target.error ?? kTailDeskInvalidInput));
    return;
  }
  var resolved = target;
  // 短 ID（'shortid' 目标，或任何直接传进来的 9 位数字 id）：先解析为完整
  // tailcat 地址，再完全复用下面的既有连接流程（验证码 / 固定密码逻辑不变）。
  // tc… 地址、TAILDESK: 配对码、IP、lan: 都不会命中这里，不经过云端。
  final shortId = extractTailDeskShortId(target.id);
  if (shortId != null) {
    final result = await TailDeskShortId.instance.resolveForConnection(context, shortId);
    if (!context.mounted || result == null) return;
    if (!result.ok || result.address == null || result.address!.isEmpty) {
      _showConnectError(context, result.error ?? kTailDeskInvalidInput);
      return;
    }
    resolved = TailDeskConnectTarget(
      id: result.address!,
      password: target.password,
      alias: target.alias,
      kind: 'shortid',
    );
    await TailDeskDeviceBg.instance.rememberAddressAlias(shortId, result.address!);
  }
  await prepareTailDeskRecord(resolved);
  if (!context.mounted) return;
  if (viewOnly) {
    await rustDeskWinManager.newRemoteDesktop(resolved.id,
        password: resolved.password, viewOnly: true);
    return;
  }
  await connect(
    context,
    resolved.id,
    password: resolved.password,
    isSharedPassword: false,
    isFileTransfer: isFileTransfer,
    isViewCamera: isViewCamera,
    isTerminal: isTerminal,
    isTcpTunneling: isTcpTunneling,
  );
}

Future<void> connectTailDeskInput(
  BuildContext context,
  String raw, {
  bool isFileTransfer = false,
  bool isViewCamera = false,
  bool isTerminal = false,
  bool isTcpTunneling = false,
  int? now,
}) {
  return connectTailDeskTarget(
    context,
    parseTailDeskConnectInput(raw, now: now),
    isFileTransfer: isFileTransfer,
    isViewCamera: isViewCamera,
    isTerminal: isTerminal,
    isTcpTunneling: isTcpTunneling,
  );
}

Future<void> connectTailDeskPairing(
    BuildContext context, TailDeskPairing pairing) {
  pairing.encode();
  return connectTailDeskTarget(
    context,
    TailDeskConnectTarget(
      id: pairing.address,
      password: pairing.password,
      alias: pairing.name,
      kind: 'pairing',
    ),
  );
}

Future<void> importTailDeskStartup(BuildContext context, String input) async {
  final text = input.trim();
  if (text.isEmpty) return;
  if (TailDeskPairing.isPairingCode(text) ||
      text.toLowerCase().startsWith('lan:') ||
      text.startsWith('tc') ||
      RegExp(r'^\d{1,3}(?:\.\d{1,3}){3}').hasMatch(text)) {
    await connectTailDeskInput(context, text);
    return;
  }
  try {
    final pairing = await loadTailDeskQrFile(text);
    if (!context.mounted) return;
    await connectTailDeskPairing(context, pairing);
  } on FormatException catch (error) {
    if (context.mounted) _showConnectError(context, translate(error.message));
  }
}

Future<TailDeskPairing> pasteTailDeskClipboardImage() async {
  try {
    final reply = jsonDecode(await bind.mainGetTaildeskClipboardImage())
        as Map<String, dynamic>;
    final error = reply['error'];
    if (error is String) throw FormatException(error);
    final bytes = base64Decode(reply['png'] as String);
    return await compute(decodeTailDeskQrImage, bytes);
  } on FfiException catch (error) {
    throw FormatException(error.message);
  }
}

bool tailDeskHistoryVisible(String id) {
  if (!isTailDeskApp()) return true;
  try {
    return bind.mainGetPeerOptionSync(id: id, key: kTailDeskHideRecent) != 'Y';
  } catch (_) {
    return true;
  }
}

final tailDeskConnectionRecords = TailDeskConnectionRecordStore();

Future<void> clearTailDeskHistory(Iterable<String> ids) async {
  ensureTailDeskRecordsLoaded();
  tailDeskConnectionRecords.clearHistory();
  await persistTailDeskRecords();
  var hidden = false;
  try {
    await bind.mainHideTaildeskRecentPeers();
    hidden = true;
  } catch (_) {}
  if (!hidden) {
    for (final id in ids) {
      final trimmed = id.trim();
      if (trimmed.isEmpty) continue;
      await bind.mainSetPeerOption(
          id: trimmed, key: kTailDeskHideRecent, value: 'Y');
    }
  }
  try {
    bind.mainLoadRecentPeers();
    gFFI.recentPeersModel.bump();
  } catch (_) {}
}

Future<bool> confirmTailDeskCompatEnable(BuildContext context) async {
  final enabled = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      key: const ValueKey('taildesk-compat-warning'),
      title: Text(translate('Allow RustDesk compatible connections')),
      content: Text(translate(kTailDeskCompatEnableWarning)),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text(translate('Cancel')),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, true),
          child: Text(translate('OK')),
        ),
      ],
    ),
  );
  return enabled == true;
}

Future<void> maybeShowTailDeskCompatHint(BuildContext context) async {
  try {
    if (bind.mainGetLocalOption(key: kTailDeskCompatHintOption) == 'Y') return;
    await bind.mainSetLocalOption(key: kTailDeskCompatHintOption, value: 'Y');
  } catch (_) {
    return;
  }
  if (!context.mounted) return;
  final message = translate(kTailDeskCompatHint);
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (messenger != null) {
    messenger.showSnackBar(SnackBar(content: Text(message)));
  } else {
    showToast(message);
  }
}

void _showConnectError(BuildContext context, String message) {
  showToast(message);
}
