// PR2 connection-record contract. UI (connection page) must call these
// functions instead of reimplementing LAN/tc split, sorting, or password rules.
//
// Badge text is [tailDeskLanBadge] ("LAN") and is not an i18n key.
// Tab label uses translate("LAN"), which is "局域网" in zh-cn.

const String tailDeskLanBadge = 'LAN';

enum TailDeskRecordKind { tailcat, lan, legacy }

class TailDeskConnectEvent {
  final String address;
  final String hostname;
  final String alias;
  final String password;
  final bool rememberPassword;
  final int connectedAtMillis;
  final bool? favorite;

  const TailDeskConnectEvent({
    required this.address,
    this.hostname = '',
    this.alias = '',
    this.password = '',
    this.rememberPassword = false,
    required this.connectedAtMillis,
    this.favorite,
  });
}

class TailDeskConnectionRecord {
  final String id;
  final TailDeskRecordKind kind;
  final String alias;
  final String hostname;
  final String address;
  final int connectedAtMillis;
  final bool favorite;
  final bool inHistory;
  final String password;

  const TailDeskConnectionRecord({
    required this.id,
    required this.kind,
    required this.alias,
    required this.hostname,
    required this.address,
    required this.connectedAtMillis,
    required this.favorite,
    required this.inHistory,
    required this.password,
  });

  String get displayAddress => tailDeskDisplayAddress(address);

  /// "LAN" for LAN and legacy IP-style rows; null for Tailcat.
  String? get badge => tailDeskRecordBadge(address);

  Map<String, dynamic> toJson() {
    final json = <String, dynamic>{
      'id': id,
      'kind': kind.name,
      'alias': alias,
      'hostname': hostname,
      'address': address,
      'connectedAtMillis': connectedAtMillis,
      'favorite': favorite,
      'inHistory': inHistory,
    };
    if (password.isNotEmpty) json['password'] = password;
    return json;
  }
}

class TailDeskConnectionRecordStore {
  final List<TailDeskConnectionRecord> _records;

  TailDeskConnectionRecordStore({List<TailDeskConnectionRecord>? records})
      : _records = List<TailDeskConnectionRecord>.of(records ?? const []);

  void replaceWith(TailDeskConnectionRecordStore other) {
    _records
      ..clear()
      ..addAll(other._records);
  }

  factory TailDeskConnectionRecordStore.fromJson(Map<String, dynamic> json) {
    final raw = json['records'];
    if (raw is! List) {
      throw const FormatException('Invalid connection address');
    }
    final records = <TailDeskConnectionRecord>[];
    final seen = <String>{};
    for (final item in raw) {
      if (item is! Map) {
        throw const FormatException('Invalid connection address');
      }
      final record = _recordFromJson(Map<String, dynamic>.from(item));
      if (!seen.add(record.id)) {
        throw const FormatException('Invalid connection address');
      }
      records.add(record);
    }
    return TailDeskConnectionRecordStore(records: records);
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'records': _records.map((record) => record.toJson()).toList(),
      };

  TailDeskConnectionRecord? get(String id) {
    for (final record in _records) {
      if (record.id == id) return record;
    }
    return null;
  }

  /// Insert or refresh a history row. A password is kept only when remember is set.
  /// The same host's LAN address and tc address stay two records.
  TailDeskConnectionRecord upsert(TailDeskConnectEvent event) {
    final address = event.address.trim();
    final kind = tailDeskClassifyAddress(address);
    if (kind == null) {
      throw const FormatException('Invalid connection address');
    }
    final id = tailDeskRecordId(address);
    final previous = get(id);
    final hostname = event.hostname.trim().isNotEmpty
        ? event.hostname.trim()
        : (previous?.hostname ?? '');
    final alias = event.alias.trim().isNotEmpty
        ? event.alias.trim()
        : (previous != null && previous.alias.isNotEmpty)
            ? previous.alias
            : (hostname.isNotEmpty ? hostname : tailDeskDisplayAddress(address));
    final record = TailDeskConnectionRecord(
      id: id,
      kind: kind,
      alias: alias,
      hostname: hostname,
      address: address,
      connectedAtMillis: event.connectedAtMillis,
      favorite: event.favorite ?? previous?.favorite ?? false,
      inHistory: true,
      password: tailDeskPasswordToStore(
        rememberPassword: event.rememberPassword,
        password: event.password,
      ),
    );
    _records.removeWhere((item) => item.id == id);
    _records.add(record);
    return record;
  }

  /// History rows, newest connection first. Id ascending breaks ties.
  List<TailDeskConnectionRecord> listRecent() =>
      _sorted((record) => record.inHistory);

  /// Favorites are independent of history. Clear history does not remove them.
  List<TailDeskConnectionRecord> listFavorites() =>
      _sorted((record) => record.favorite);

  /// Removes one row from history and favorites. Returns false if missing.
  bool delete(String id) {
    final before = _records.length;
    _records.removeWhere((record) => record.id == id);
    return _records.length != before;
  }

  /// Drops history. Favorite rows remain and disappear from [listRecent].
  void clearHistory() {
    final kept = <TailDeskConnectionRecord>[];
    for (final record in _records) {
      if (!record.inHistory && !record.favorite) continue;
      if (!record.favorite) continue;
      kept.add(TailDeskConnectionRecord(
        id: record.id,
        kind: record.kind,
        alias: record.alias,
        hostname: record.hostname,
        address: record.address,
        connectedAtMillis: record.connectedAtMillis,
        favorite: true,
        inHistory: false,
        password: record.password,
      ));
    }
    _records
      ..clear()
      ..addAll(kept);
  }

  List<TailDeskConnectionRecord> _sorted(
      bool Function(TailDeskConnectionRecord record) include) {
    final items = _records.where(include).toList();
    items.sort((a, b) {
      final byTime = b.connectedAtMillis.compareTo(a.connectedAtMillis);
      if (byTime != 0) return byTime;
      return a.id.compareTo(b.id);
    });
    return items;
  }
}

List<String> tailDeskPreferredRecentIds(
  Iterable<String> ids, {
  String? Function(String canonicalId)? currentAddress,
}) {
  final groups = <String, List<String>>{};
  final order = <String>[];
  for (final id in ids) {
    String key;
    try {
      key = tailDeskRecordId(id);
    } on FormatException {
      key = id;
    }
    if (!groups.containsKey(key)) order.add(key);
    groups.putIfAbsent(key, () => []).add(id);
  }
  final preferred = <String>[];
  for (final key in order) {
    final group = groups[key]!;
    final current = currentAddress?.call(key);
    if (current != null && group.contains(current)) {
      preferred.add(current);
    } else {
      preferred.add(group.first);
    }
  }
  return preferred;
}

/// Empty unless the user opted in.
String tailDeskPasswordToStore({
  required bool rememberPassword,
  required String password,
}) {
  if (!rememberPassword) return '';
  return password;
}

TailDeskRecordKind? tailDeskClassifyAddress(String address) {
  final value = address.trim();
  if (value.length > 40 && _tailcat.hasMatch(value)) {
    return TailDeskRecordKind.tailcat;
  }
  if (_lan.hasMatch(value) || _ipv4.hasMatch(value)) {
    return TailDeskRecordKind.lan;
  }
  if (_legacyPort.hasMatch(value) || _userHost.hasMatch(value)) {
    return TailDeskRecordKind.legacy;
  }
  return null;
}

/// Tailcat and legacy ids are the address itself. LAN ids are `lan:<ip>`.
String tailDeskRecordId(String address) {
  final value = address.trim();
  final kind = tailDeskClassifyAddress(value);
  if (kind == null) {
    throw const FormatException('Invalid connection address');
  }
  if (kind == TailDeskRecordKind.lan) {
    final ip = _lanIp(value);
    if (ip == null) {
      throw const FormatException('Invalid connection address');
    }
    return 'lan:$ip';
  }
  return value;
}

/// `tc8f3a…c21` for long addresses. Strings of 12 characters or fewer stay whole.
String tailDeskShortAddress(String address) {
  if (address.length <= 12) return address;
  return '${address.substring(0, 6)}…${address.substring(address.length - 3)}';
}

String tailDeskDisplayAddress(String address) {
  final value = address.trim();
  switch (tailDeskClassifyAddress(value)) {
    case TailDeskRecordKind.tailcat:
      return tailDeskShortAddress(value);
    case TailDeskRecordKind.lan:
      return _lanIp(value) ?? value;
    case TailDeskRecordKind.legacy:
      final port = _legacyPort.firstMatch(value);
      if (port != null) return port.group(1)!;
      final at = value.lastIndexOf('@');
      if (at >= 0 && _userHost.hasMatch(value)) return value.substring(at + 1);
      return value;
    case null:
      return value;
  }
}

String? tailDeskRecordBadge(String address) {
  final kind = tailDeskClassifyAddress(address);
  if (kind == TailDeskRecordKind.lan || kind == TailDeskRecordKind.legacy) {
    return tailDeskLanBadge;
  }
  return null;
}

final RegExp _tailcat = RegExp(r'^tc[A-Za-z0-9_-]+$');
final RegExp _ipv4 = RegExp(
    r'^(?:25[0-5]|2[0-4]\d|1?\d?\d)(?:\.(?:25[0-5]|2[0-4]\d|1?\d?\d)){3}$');
final RegExp _lan = RegExp(
    r'^lan:((?:25[0-5]|2[0-4]\d|1?\d?\d)(?:\.(?:25[0-5]|2[0-4]\d|1?\d?\d)){3}):(\d+)/([0-9a-fA-F]+)$');
final RegExp _legacyPort = RegExp(
    r'^((?:25[0-5]|2[0-4]\d|1?\d?\d)(?:\.(?:25[0-5]|2[0-4]\d|1?\d?\d)){3}):(\d+)$');
final RegExp _userHost = RegExp(r'^[^@\s]+@[^@\s:]+$');

String? _lanIp(String value) {
  final lan = _lan.firstMatch(value);
  if (lan != null) return lan.group(1);
  if (_ipv4.hasMatch(value)) return value;
  return null;
}

TailDeskConnectionRecord _recordFromJson(Map<String, dynamic> json) {
  final address = json['address'];
  final id = json['id'];
  final kindName = json['kind'];
  final alias = json['alias'];
  final hostname = json['hostname'];
  final connectedAt = json['connectedAtMillis'];
  final favorite = json['favorite'];
  final inHistory = json['inHistory'];
  final password = json['password'] ?? '';
  if (address is! String ||
      id is! String ||
      kindName is! String ||
      alias is! String ||
      hostname is! String ||
      connectedAt is! int ||
      favorite is! bool ||
      inHistory is! bool ||
      password is! String) {
    throw const FormatException('Invalid connection address');
  }
  final kind = tailDeskClassifyAddress(address);
  if (kind == null || kind.name != kindName || tailDeskRecordId(address) != id) {
    throw const FormatException('Invalid connection address');
  }
  return TailDeskConnectionRecord(
    id: id,
    kind: kind,
    alias: alias,
    hostname: hostname,
    address: address,
    connectedAtMillis: connectedAt,
    favorite: favorite,
    inHistory: inHistory,
    password: password,
  );
}
