import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:taildesk/common.dart';
import 'package:taildesk/common/device_online.dart';
import 'package:taildesk/common/formatter/id_formatter.dart';
import 'package:taildesk/desktop/cloud/taildesk_cloud_api.dart';
import 'package:taildesk/desktop/pages/taildesk_main_page.dart'
    show TailDeskMainController;
import 'package:taildesk/desktop/ui/pages/remote/device_selection.dart';
import 'package:taildesk/desktop/ui/tokens.dart';
import 'package:taildesk/desktop/ui/widgets/common.dart';
import 'package:taildesk/desktop/ui/widgets/inputs.dart';
import 'package:taildesk/models/platform_model.dart';

/// 「全部设备」页（侧栏「我的设备」分组最下面的入口）。
///
/// 把同一账号下的云端设备、地址簿、收藏与最近连接过的设备合并去重，
/// 像 UU 的「全部设备」一样在右侧按 电脑 / 手机·平板 / 其他 分组列出，
/// 每组内在线设备排在前面。地址簿不再单独成 tab —— 条目直接并入这里。
class AllDevicesPage extends StatefulWidget {
  const AllDevicesPage({Key? key}) : super(key: key);

  @override
  State<AllDevicesPage> createState() => _AllDevicesPageState();
}

class _AllDevices {
  final String id;
  String name;
  String platform;
  bool online;
  bool isSelf;
  final List<String> tags;

  _AllDevices({
    required this.id,
    this.name = '',
    this.platform = '',
    this.online = false,
    this.isSelf = false,
    List<String>? tags,
  }) : tags = tags ?? [];
}

class _AllDevicesPageState extends State<AllDevicesPage> {
  TailDeskCloudApi get _api => TailDeskCloudApi.instance;

  String _myId = '';
  List<CloudDevice> _cloud = const [];
  List<CloudAddress> _book = const [];
  bool _loading = false;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _api.addListener(_onAuthChanged);
    _timer = Timer.periodic(const Duration(seconds: 45), (_) {
      if (mounted) setState(() {});
    });
    _loadMyId();
    _refresh();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _api.removeListener(_onAuthChanged);
    super.dispose();
  }

  void _onAuthChanged() {
    if (!mounted) return;
    _refresh();
  }

  Future<void> _loadMyId() async {
    var id = '';
    try {
      id = (await bind.mainGetOption(key: 'tailcat-addr')).trim();
    } catch (_) {}
    if (!mounted) return;
    setState(() => _myId = id);
  }

  Future<void> _refresh() async {
    if (!_api.isLoggedIn) {
      if (mounted) {
        setState(() {
          _cloud = const [];
          _book = const [];
          _loading = false;
        });
      }
      return;
    }
    if (mounted) setState(() => _loading = true);
    var cloud = <CloudDevice>[];
    var book = <CloudAddress>[];
    try {
      cloud = await _api.listDevices();
    } catch (_) {}
    try {
      book = await _api.loadAddressBook();
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _cloud = cloud;
      _book = book;
      _loading = false;
    });
  }

  // ------------------------------------------------------------ 数据合并

  List<_AllDevices> _collect() {
    final map = <String, _AllDevices>{};
    void add(String id,
        {String name = '',
        String platform = '',
        bool online = false,
        bool self = false,
        String tag = ''}) {
      if (id.isEmpty) return;
      final cur = map[id];
      if (cur == null) {
        map[id] = _AllDevices(
          id: id,
          name: name,
          platform: platform,
          online: online,
          isSelf: self,
          tags: [if (tag.isNotEmpty) tag],
        );
      } else {
        if (cur.name.isEmpty && name.isNotEmpty) cur.name = name;
        if (cur.platform.isEmpty && platform.isNotEmpty) {
          cur.platform = platform;
        }
        cur.online = cur.online || online;
        cur.isSelf = cur.isSelf || self;
        if (tag.isNotEmpty && !cur.tags.contains(tag)) cur.tags.add(tag);
      }
    }

    bool cloudOnline(String id) => _api.isDeviceOnline(id);

    String peerName(dynamic peer) => peer.alias.isNotEmpty
        ? peer.alias
        : (peer.hostname.isNotEmpty ? peer.hostname : '');

    for (final peer in gFFI.recentPeersModel.peers) {
      add(peer.id,
          name: peerName(peer),
          platform: peer.platform,
          online: isPeerOnlineAnywhere(peer),
          tag: '最近');
    }
    for (final peer in gFFI.favoritePeersModel.peers) {
      add(peer.id,
          name: peerName(peer),
          platform: peer.platform,
          online: isPeerOnlineAnywhere(peer),
          tag: '收藏');
    }
    for (final d in _cloud) {
      add(d.deviceId,
          name: d.name,
          platform: d.platform,
          online: isDeviceOnlineAnywhere(d.deviceId));
    }
    for (final a in _book) {
      add(a.deviceId,
          name: a.name, platform: '', online: isDeviceOnlineAnywhere(a.deviceId));
    }
    if (_myId.isNotEmpty) {
      add(_myId,
          name: '本机', platform: Platform.operatingSystem, online: true, self: true);
    }
    for (final d in map.values) {
      if (d.name.isEmpty) d.name = formatID(d.id);
    }
    // 按 id 合并之后，再按「名称（忽略大小写）+ 平台」合并一次：
    // 同一台机器在「最近」里存的是上次连接时的旧 tailcat 地址，云端的 device_id 是
    // 心跳上报的新地址 —— 地址变了 id 就不同，但主机名相同；不合并的话「全部设备」
    // 里同一台电脑会出现两条（最近一条 + 云端一条）。合并时优先保留云端那份 id。
    final cloudIds = <String>{for (final d in _cloud) d.deviceId};
    final merged = <String, _AllDevices>{};
    final nameKeys = <String, String>{}; // nameKey -> merged 里的 id
    for (final d in map.values) {
      final nameKey = d.name.trim().toLowerCase();
      final platKey = d.platform.trim().toLowerCase();
      final key = nameKey.isEmpty ? null : '$nameKey|$platKey';
      final existingId = key == null ? null : nameKeys[key];
      if (existingId == null) {
        merged[d.id] = d;
        if (key != null) nameKeys[key] = d.id;
        continue;
      }
      final cur = merged[existingId]!;
      final preferNew = cloudIds.contains(d.id) && !cloudIds.contains(cur.id);
      final target = preferNew ? d : cur;
      final other = preferNew ? cur : d;
      if (preferNew) merged.remove(existingId);
      target.online = target.online || other.online;
      target.isSelf = target.isSelf || other.isSelf;
      if (target.platform.isEmpty) target.platform = other.platform;
      if (target.name.isEmpty) target.name = other.name;
      for (final t in other.tags) {
        if (!target.tags.contains(t)) target.tags.add(t);
      }
      merged[target.id] = target;
      if (key != null) nameKeys[key] = target.id;
    }
    return merged.values.toList();
  }

  static bool _isMobile(String platform) {
    final s = platform.toLowerCase();
    return s == 'android' || s == 'ios' || s == 'harmony' || s == 'harmonyos';
  }

  static bool _isDesktop(String platform) {
    final s = platform.toLowerCase();
    return s == 'windows' || s == 'win32' || s == 'macos' || s == 'darwin' ||
        s == 'linux';
  }

  void _sortGroup(List<_AllDevices> list) {
    list.sort((a, b) {
      if (a.online != b.online) return a.online ? -1 : 1;
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
  }

  // ------------------------------------------------------------ 视图

  @override
  Widget build(BuildContext context) {
    final p = TdPalette.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PageHeader(
          title: '全部设备',
          subtitle: '账号下的设备，以及这台电脑连接过的设备',
          trailing: _loading
              ? StatusPill(
                  label: '同步中…', tone: TdTone.busy, pulse: true)
              : null,
        ),
        Expanded(
          child: AnimatedBuilder(
            animation: Listenable.merge(
                [gFFI.recentPeersModel, gFFI.favoritePeersModel]),
            builder: (context, _) {
              final all = _collect();
              final pc = all.where((d) => _isDesktop(d.platform)).toList();
              final mobile =
                  all.where((d) => _isMobile(d.platform)).toList();
              final other = all
                  .where((d) => !_isDesktop(d.platform) && !_isMobile(d.platform))
                  .toList();
              _sortGroup(pc);
              _sortGroup(mobile);
              _sortGroup(other);
              final groups = <(String, IconData, List<_AllDevices>)>[
                ('电脑', Icons.computer_rounded, pc),
                ('手机 / 平板', Icons.phone_android_rounded, mobile),
                ('其他设备', Icons.devices_other_rounded, other),
              ];
              final hasAny = pc.isNotEmpty || mobile.isNotEmpty || other.isNotEmpty;
              return ListView(
                padding: const EdgeInsets.fromLTRB(
                    TdSpace.page, 8, TdSpace.page, 24),
                children: [
                  if (!_api.isLoggedIn) _loginBanner(p),
                  if (!hasAny)
                    const TdEmptyState(
                      icon: Icons.grid_view_rounded,
                      title: '还没有设备',
                      hint: '连接过一台设备，或登录账号后，这里会出现你的全部设备',
                    ),
                  for (final g in groups)
                    if (g.$3.isNotEmpty) ...[
                      Padding(
                        padding: const EdgeInsets.fromLTRB(0, 14, 0, 6),
                        child: Row(
                          children: [
                            Icon(Icons.expand_more_rounded,
                                size: 18, color: p.muted),
                            const SizedBox(width: 4),
                            Text(
                              g.$1,
                              style: TdFont.label.copyWith(
                                  color: p.text2, fontWeight: FontWeight.w600),
                            ),
                            const SizedBox(width: 6),
                            Text(
                              '${g.$3.length}',
                              style: TdFont.desc.copyWith(color: p.muted),
                            ),
                          ],
                        ),
                      ),
                      for (final d in g.$3) _deviceRow(p, d),
                    ],
                ],
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _loginBanner(TdPalette p) {
    return Container(
      margin: const EdgeInsets.only(bottom: 4),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: p.accentSoft,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: p.accentLine),
      ),
      child: Row(
        children: [
          Icon(Icons.info_outline_rounded, size: 16, color: p.accentInk),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '未登录：目前只显示这台电脑连接过的设备；登录后还会同步账号下的设备和地址簿。',
              style: TdFont.desc.copyWith(color: p.accentInk),
            ),
          ),
        ],
      ),
    );
  }

  /// 点设备不再直接连接：先选中并跳到右侧「设备详情」页。
  void _openDetail(_AllDevices d) {
    TailDeskDeviceSelection.instance.select(
      id: d.id,
      name: d.name,
      platform: d.platform,
      online: d.online,
      isSelf: d.isSelf,
    );
    if (Get.isRegistered<TailDeskMainController>()) {
      Get.find<TailDeskMainController>().nav.value = 5;
    }
  }

  Widget _deviceRow(TdPalette p, _AllDevices d) {
    final tags = <(String, int)>[];
    if (d.isSelf) tags.add(('本机', TdTone.busy));
    for (final t in d.tags) {
      tags.add((t, TdTone.offline));
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: p.surface,
          borderRadius: BorderRadius.circular(TdSpace.ctrlRadius),
          border: Border.all(color: p.line),
        ),
        child: DeviceListItem(
          name: d.name,
          id: d.id,
          // 完整 tailcat 地址太长，列表里不再显示第二行；详情页仍可查看复制。
          showId: false,
          online: d.online,
          isSelf: d.isSelf,
          platform: d.platform,
          tags: tags,
          onTap: d.isSelf ? null : () => _openDetail(d),
          onMore: null,
        ),
      ),
    );
  }
}
