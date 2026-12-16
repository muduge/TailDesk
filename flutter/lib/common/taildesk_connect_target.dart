import 'taildesk_pairing.dart';
import 'taildesk_short_id_format.dart';
import '../models/platform_model.dart';

const kTailDeskHint = 'tc… / 9 位短 ID / lan: / TAILDESK: pairing code';
const kTailDeskCompatChip = 'Compatible with RustDesk · Unencrypted';
const kTailDeskEncryptedChip = 'Encrypted direct connection';
const kTailDeskCompatHint = 'compat-lan-hint';
const kTailDeskCompatEnableWarning = 'compat-lan-enable-warning';
const kTailDeskClearHistory = 'Clear history';
const kTailDeskClearHistoryTitle = 'Clear connection history?';
const kTailDeskClearHistoryBody = 'Favorites are kept.';
const kTailDeskNoRecords = 'No records';
const kTailDeskNoFavorites = 'No favorites';
const kTailDeskSearching = 'Searching…';
const kTailDeskLanEmptyHint =
    'No devices found yet. Make sure the other device is sharing on the same LAN, or enter its IP.';
const kTailDeskScanTooltip = 'Scan to connect';
const kTailDeskScreenTooltip = 'Recognize screen or clipboard QR';
const kTailDeskGalleryTooltip = 'Recognize QR from gallery';
const kTailDeskImageTooltip = 'Recognize QR from image';
const kTailDeskInvalidInput = 'Invalid connection address';
const kTailDeskLanTab = 'LAN';

const kTailDeskHideRecent = 'taildesk-hide-recent';
const kTailDeskCompatHintOption = 'taildesk-compat-lan-hint';

bool isTailDeskApp() {
  try {
    return bind.mainGetAppNameSync() == 'TailDesk';
  } catch (_) {
    return false;
  }
}

class TailDeskConnectTarget {
  final String id;
  final String? password;
  final String? alias;
  final String kind;
  final String? error;

  const TailDeskConnectTarget({
    required this.id,
    this.password,
    this.alias,
    required this.kind,
    this.error,
  });

  bool get ok => error == null && id.isNotEmpty;
}

TailDeskConnectTarget parseTailDeskConnectInput(String raw, {int? now}) {
  final text = raw.trim();
  if (text.isEmpty) {
    return const TailDeskConnectTarget(
      id: '',
      kind: 'invalid',
      error: kTailDeskInvalidInput,
    );
  }
  if (TailDeskPairing.isPairingCode(text)) {
    try {
      final pairing = TailDeskPairing.parse(text, now: now);
      return TailDeskConnectTarget(
        id: pairing.address,
        password: pairing.password,
        alias: pairing.name,
        kind: 'pairing',
      );
    } on FormatException catch (error) {
      return TailDeskConnectTarget(
        id: '',
        kind: 'invalid',
        error: error.message,
      );
    }
  }
  if (text.toLowerCase().startsWith('lan:')) {
    final normalized = 'lan:${text.substring(4)}';
    if (!_lanAddress(normalized)) {
      return const TailDeskConnectTarget(
        id: '',
        kind: 'invalid',
        error: kTailDeskInvalidInput,
      );
    }
    return TailDeskConnectTarget(
      id: normalized,
      kind: 'lan',
    );
  }
  if (TailDeskPairing.isAddress(text)) {
    return TailDeskConnectTarget(
      id: text,
      kind: 'tc',
    );
  }
  if (_ipAddress(text)) {
    return TailDeskConnectTarget(
      id: text,
      kind: 'ip',
    );
  }
  // 9 位数字短 ID（允许夹空格 / 连字符）：先作为独立的 'shortid' 目标，
  // 由连接入口异步解析为完整 tc 地址后再走原有连接流程。
  final shortId = extractTailDeskShortId(text);
  if (shortId != null) {
    return TailDeskConnectTarget(
      id: shortId,
      kind: 'shortid',
    );
  }
  return const TailDeskConnectTarget(
    id: '',
    kind: 'invalid',
    error: kTailDeskInvalidInput,
  );
}

String? tailDeskLanIp(String id) {
  final matched =
      RegExp(r'^lan:(\d{1,3}(?:\.\d{1,3}){3}):\d{1,5}/').firstMatch(id);
  return matched?.group(1);
}

bool _lanAddress(String value) {
  final matched =
      RegExp(r'^lan:(\d{1,3}(?:\.\d{1,3}){3}):(\d{1,5})/([A-Fa-f0-9]+)$')
          .firstMatch(value);
  if (matched == null) return false;
  return _ipv4(matched.group(1)!) && _port(matched.group(2)!);
}

bool _ipAddress(String value) {
  final matched =
      RegExp(r'^(\d{1,3}(?:\.\d{1,3}){3})(?::(\d{1,5}))?$').firstMatch(value);
  if (matched != null) {
    if (!_ipv4(matched.group(1)!)) return false;
    final port = matched.group(2);
    return port == null || _port(port);
  }
  return _ipv6(value);
}

/// Same grammar as `hbb_common::is_ipv6_str`. Leading or trailing `::`
/// (`::1`, `fd00::`) and a bracketed address with no port (`[fd00::1]`) do not match.
bool _ipv6(String value) {
  return RegExp(
    r'^((([a-fA-F0-9]{1,4}:{1,2})+[a-fA-F0-9]{1,4})|(\[([a-fA-F0-9]{1,4}:{1,2})+[a-fA-F0-9]{1,4}\]:\d+))$',
  ).hasMatch(value);
}

bool _ipv4(String value) {
  final parts = value.split('.');
  if (parts.length != 4) return false;
  for (final part in parts) {
    final octet = int.tryParse(part);
    if (octet == null || octet > 255) return false;
  }
  return true;
}

bool _port(String value) {
  final port = int.tryParse(value);
  return port != null && port > 0 && port <= 65535;
}
