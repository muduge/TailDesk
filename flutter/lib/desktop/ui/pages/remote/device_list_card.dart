import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:taildesk/common.dart';
import 'package:taildesk/common/formatter/id_formatter.dart';
import 'package:taildesk/common/taildesk_connect.dart';
import 'package:taildesk/common/taildesk_connect_target.dart';
import 'package:taildesk/common/widgets/dialog.dart';
import 'package:taildesk/common/widgets/peers_view.dart';
import 'package:taildesk/consts.dart';
import 'package:taildesk/desktop/cloud/taildesk_cloud_api.dart';
import 'package:taildesk/desktop/ui/pages/remote/address_book_tab.dart';
import 'package:taildesk/desktop/ui/pages/remote/my_devices_tab.dart';
import 'package:taildesk/desktop/ui/tokens.dart';
import 'package:taildesk/desktop/ui/widgets/common.dart';
import 'package:taildesk/desktop/ui/widgets/inputs.dart';
import 'package:taildesk/desktop/widgets/material_mod_popup_menu.dart' as mod_menu;
import 'package:taildesk/desktop/widgets/popup_menu.dart';
import 'package:taildesk/models/peer_model.dart';
import 'package:taildesk/models/platform_model.dart';

/// 设备列表卡片。
///
/// 四个分段 tab：最近 / 收藏 / 局域网 直接复用旧 peer-tab 的三个数据源：
/// 最近 = [gFFI.recentPeersModel]，收藏 = [gFFI.favoritePeersModel]，
/// 局域网 = [TailDeskLanDirectory]（局域网目录，3 秒轮询）；
/// 地址簿 = [AddressBookTab]（云端地址簿，登录后同步）。
/// 连接与设备动作全部调用旧实现里的既有函数，不新增协议逻辑。
class DeviceListCard extends StatefulWidget {
  /// 本机 ID，用于给本机设备打「本机」标签。
  final String myId;

  /// 不为空时：单击设备行不直接连接，而是回调给父页面（用于「我的设备」
  /// 的右半边详情栏）。为空时保持原行为：单击直接连接。
  final ValueChanged<DeviceListCardSelection>? onSelect;

  /// 当前选中的设备地址（左侧列表高亮）。
  final String? selectedId;

  const DeviceListCard({
    Key? key,
    this.myId = '',
    this.onSelect,
    this.selectedId,
  }) : super(key: key);

  @override
  State<DeviceListCard> createState() => _DeviceListCardState();
}

class _DeviceListCardState extends State<DeviceListCard> {
  static const int _tabRecent = 0;
  static const int _tabFav = 1;
  static const int _tabLan = 2;
  static const int _tabBook = 3;
  static const int _tabMine = 4;

  static const Map<String, String> _sortLabels = {
    PeerSortType.remoteId: '按 ID',
    PeerSortType.remoteHost: '按主机名',
    PeerSortType.username: '按用户名',
    PeerSortType.status: '按在线状态',
  };

  int _tab = _tabRecent;
  String _search = '';
  String _sort = PeerSortType.remoteId;
  bool _grid = false;
  Set<String> _favs = {};
  List<String> _cachedIds = const [];
  RelativeRect _menuPos = RelativeRect.fill;

  final _searchController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _sort = _readSort();
    _grid = _readGrid();
    bind.mainLoadRecentPeers();
    bind.mainLoadFavPeers();
    _reloadFavs();
    TailDeskLanDirectory.instance.addListener(_onLanChanged);
    TailDeskLanDirectory.instance.retain();
  }

  @override
  void dispose() {
    TailDeskLanDirectory.instance.removeListener(_onLanChanged);
    TailDeskLanDirectory.instance.release();
    _searchController.dispose();
    super.dispose();
  }

  void _onLanChanged() {
    if (mounted) setState(() {});
  }

  // ------------------------------------------------------------ 本地选项

  String _readSort() {
    var sort = PeerSortType.remoteId;
    try {
      final saved = bind.getLocalFlutterOption(k: kOptionPeerSorting);
      if (PeerSortType.values.contains(saved)) sort = saved;
    } catch (e) {
      debugPrint('read peer sort failed: $e');
    }
    return sort;
  }

  bool _readGrid() {
    var grid = false;
    try {
      // 与旧 peer_tab_page 的编号一致：0 = 网格。
      grid = bind.getLocalFlutterOption(k: kOptionPeerCardUiType) == '0';
    } catch (e) {
      debugPrint('read peer card ui type failed: $e');
    }
    return grid;
  }

  void _setSort(String value) {
    if (_sort == value) return;
    setState(() => _sort = value);
    try {
      bind.setLocalFlutterOption(k: kOptionPeerSorting, v: value);
    } catch (e) {
      debugPrint('store peer sort failed: $e');
    }
  }

  void _toggleGrid() {
    setState(() => _grid = !_grid);
    try {
      bind.setLocalFlutterOption(
          k: kOptionPeerCardUiType, v: _grid ? '0' : '2');
    } catch (e) {
      debugPrint('store peer card ui type failed: $e');
    }
  }

  // ------------------------------------------------------------ 数据

  Future<void> _reloadFavs() async {
    try {
      final favs = await bind.mainGetFav();
      if (!mounted) return;
      setState(() => _favs = favs.toSet());
    } catch (e) {
      debugPrint('load favorites failed: $e');
    }
  }

  void _switchTab(int tab) {
    if (_tab == tab) return;
    setState(() => _tab = tab);
    gFFI.peerTabModel.setMultiSelectionMode(false);
    if (tab == _tabRecent) {
      bind.mainLoadRecentPeers();
    } else if (tab == _tabFav) {
      bind.mainLoadFavPeers();
    }
  }

  /// 复刻 peers_view 的过滤顺序：先按 tab 过滤，再搜索，再排序。
  List<Peer> _visiblePeers(List<Peer> raw) {
    var peers = raw.toList(growable: true);
    if (_tab == _tabRecent) {
      peers = peers.where((peer) => tailDeskHistoryVisible(peer.id)).toList();
      if (isTailDeskApp()) {
        final keep =
            tailDeskVisibleRecentIds(peers.map((peer) => peer.id)).toSet();
        peers = peers.where((peer) => keep.contains(peer.id)).toList();
      }
    }
    final query = _search.trim().toLowerCase();
    if (query.isNotEmpty) {
      final compact = query.replaceAll(' ', '');
      peers = peers.where((peer) {
        return peer.id.toLowerCase().contains(compact) ||
            formatID(peer.id).toLowerCase().contains(compact) ||
            peer.alias.toLowerCase().contains(query) ||
            peer.hostname.toLowerCase().contains(query) ||
            peer.username.toLowerCase().contains(query);
      }).toList();
    }
    _sortPeers(peers);
    return peers;
  }

  void _sortPeers(List<Peer> peers) {
    switch (_sort) {
      case PeerSortType.remoteHost:
        peers.sort((a, b) =>
            a.hostname.toLowerCase().compareTo(b.hostname.toLowerCase()));
        break;
      case PeerSortType.username:
        peers.sort((a, b) =>
            a.username.toLowerCase().compareTo(b.username.toLowerCase()));
        break;
      case PeerSortType.status:
        peers.sort((a, b) => (_peerOnline(a) ? 0 : 1) - (_peerOnline(b) ? 0 : 1));
        break;
      default:
        peers.sort((a, b) => a.getId().compareTo(b.getId()));
    }
  }

  /// TailDesk 没有中心 rendezvous 服务器，`peer.online`（RustDesk 的在线推送）
  /// 永远是 false，直接显示就会「明明在线却显示离线」。这里按可信来源判断：
  /// 局域网发现到了 / 云端心跳 120 秒内 / 对端自己报了在线。
  bool _peerOnline(Peer peer) =>
      peer.online ||
      TailDeskLanDirectory.instance.match(peer.id) != null ||
      TailDeskCloudApi.instance.isDeviceOnline(peer.id);

  String _shortTime(int millis) {
    final d = DateTime.fromMillisecondsSinceEpoch(millis);
    String two(int v) => v.toString().padLeft(2, '0');
    final now = DateTime.now();
    final sameDay =
        d.year == now.year && d.month == now.month && d.day == now.day;
    return sameDay
        ? '${two(d.hour)}:${two(d.minute)}'
        : '${two(d.month)}-${two(d.day)} ${two(d.hour)}:${two(d.minute)}';
  }

  /// 保持 [PeerTabModel] 的当前列表缓存，多选/全选依赖它。
  void _cacheVisible(List<Peer> peers) {
    final ids = peers.map((peer) => peer.id).toList(growable: false);
    if (listEquals(_cachedIds, ids)) return;
    _cachedIds = ids;
    gFFI.peerTabModel.setCurrentTabCachedPeers(peers);
  }

  _DeviceEntry _entryOfPeer(Peer peer) {
    final isSelf = widget.myId.isNotEmpty && peer.id == widget.myId;
    final lan = TailDeskLanDirectory.instance.match(peer.id);
    final online = _peerOnline(peer);
    // 未知在线状态时不要谎报「离线」：改为显示上次连接时间（没有记录就不打标签）。
    final record = tailDeskConnectionRecords.get(peer.id);
    final tags = <(String, int)>[
      if (online)
        ('在线', TdTone.online)
      else if (record != null && record.connectedAtMillis > 0)
        ('上次连接 ${_shortTime(record.connectedAtMillis)}', TdTone.neutral),
    ];
    if (isSelf) tags.add(('本机', TdTone.neutral));
    if (lan != null && !lan.encrypted) tags.add(('兼容', TdTone.busy));
    final name = peer.alias.isNotEmpty
        ? peer.alias
        : (peer.hostname.isNotEmpty ? peer.hostname : formatID(peer.id));
    return _DeviceEntry(
      peer: peer,
      name: name,
      id: formatID(peer.id),
      online: online ? true : null,
      isSelf: isSelf,
      tags: tags,
    );
  }

  List<_DeviceEntry> _lanEntries() {
    final query = _search.trim().toLowerCase();
    final devices = TailDeskLanDirectory.instance.devices.where((device) {
      if (query.isEmpty) return true;
      return device.name.toLowerCase().contains(query) ||
          device.ip.toLowerCase().contains(query) ||
          device.address.toLowerCase().contains(query);
    }).toList();
    devices.sort((a, b) => _lanName(a).toLowerCase().compareTo(
        _lanName(b).toLowerCase()));
    return devices.map((device) {
      final tags = <(String, int)>[('在线', TdTone.online)];
      if (!device.encrypted) tags.add(('兼容', TdTone.busy));
      return _DeviceEntry(
        lan: device,
        name: _lanName(device),
        id: device.address.isEmpty ? device.ip : device.address,
        online: true,
        tags: tags,
      );
    }).toList();
  }

  String _lanName(TailDeskLanDevice device) =>
      device.name.isNotEmpty ? device.name : device.ip;

  // ------------------------------------------------------------ 动作

  void _activate(_DeviceEntry entry) {
    final peer = entry.peer;
    if (peer != null && gFFI.peerTabModel.multiSelectionMode) {
      gFFI.peerTabModel.select(peer);
      return;
    }
    final onSelect = widget.onSelect;
    if (onSelect != null) {
      // 有右侧详情栏：单击只选中，连接由详情栏的按钮发起。
      onSelect(_selectionOf(entry));
      return;
    }
    if (peer == null) {
      final device = entry.lan;
      if (device != null) _openLan(device);
      return;
    }
    connect(context, peer.id);
  }

  DeviceListCardSelection _selectionOf(_DeviceEntry entry) =>
      DeviceListCardSelection(
        id: entry.id,
        name: entry.name,
        online: entry.online,
        tags: List<(String, int)>.unmodifiable(entry.tags),
        peer: entry.peer,
        lan: entry.lan,
      );

  bool _autoSelectArmed = false;

  /// 刚打开「我的设备」、还没有选中项时，默认选第一台，右侧直接有内容可看。
  void _maybeAutoSelect(List<_DeviceEntry> entries) {
    if (widget.onSelect == null || widget.selectedId != null) {
      _autoSelectArmed = false;
      return;
    }
    if (entries.isEmpty || _autoSelectArmed) return;
    _autoSelectArmed = true;
    final first = entries.first;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || widget.selectedId != null) return;
      widget.onSelect?.call(_selectionOf(first));
    });
  }

  Future<void> _openLan(TailDeskLanDevice device,
      {bool isFileTransfer = false, bool isTerminal = false}) async {
    if (!device.encrypted) {
      await maybeShowTailDeskCompatHint(context);
    }
    if (!context.mounted) return;
    await connectTailDeskTarget(
      context,
      TailDeskConnectTarget(id: device.address, kind: 'lan'),
      isFileTransfer: isFileTransfer,
      isTerminal: isTerminal,
    );
  }

  MenuEntryBase<String> _action(String label, Function() run,
      {bool danger = false}) {
    return MenuEntryButton<String>(
      childBuilder: (style) => Text(label,
          style: danger
              ? style?.copyWith(color: const Color(0xFFDC2626))
              : style),
      proc: run,
      padding: kDesktopMenuPadding,
      dismissOnClicked: true,
    );
  }

  List<MenuEntryBase<String>> _peerMenuItems(_DeviceEntry entry) {
    final peer = entry.peer!;
    final id = peer.id;
    final items = <MenuEntryBase<String>>[
      _action('连接', () => connect(context, id)),
      _action('文件传输',
          () => connect(context, id, isFileTransfer: true)),
      _action('查看摄像头',
          () => connect(context, id, isViewCamera: true)),
      _action('终端', () => connect(context, id, isTerminal: true)),
    ];
    if (peer.platform == kPeerPlatformWindows) {
      items.add(_action('终端（管理员）', () {
        setEnvTerminalAdmin();
        connect(context, id, isTerminal: true);
      }));
    }
    if (isDesktop && peer.platform != kPeerPlatformAndroid) {
      items.add(_action('TCP 隧道',
          () => connect(context, id, isTcpTunneling: true)));
    }
    if (isWindows && peer.platform == kPeerPlatformWindows) {
      items.add(_action('RDP', () => connect(context, id, isRDP: true)));
      items.add(_action('RDP 设置', () => _rdpSettings(id)));
    }
    if (isWindows) {
      items.add(_action('创建桌面快捷方式', () => _createShortcut(id)));
    }
    items.add(MenuEntryDivider());
    if (isMobile || isDesktop || isWebDesktop) {
      items.add(_action('重命名', () => _rename(entry)));
    }
    final fav = _favs.contains(id);
    items.add(_action(fav ? '取消收藏' : '收藏',
        () => _toggleFav(id, remove: fav)));
    items.add(MenuEntryDivider());
    items.add(_action('删除', () => _delete(entry), danger: true));
    return items;
  }

  /// 局域网设备的动作集与旧 taildesk_lan_peers_tab 一致。
  List<MenuEntryBase<String>> _lanMenuItems(_DeviceEntry entry) {
    final device = entry.lan!;
    final items = <MenuEntryBase<String>>[
      _action('连接', () => _openLan(device)),
    ];
    if (device.encrypted) {
      items.add(_action(
          '文件传输', () => _openLan(device, isFileTransfer: true)));
      if (device.showsTerminal) {
        items.add(_action('终端', () => _openLan(device, isTerminal: true)));
      }
    }
    return items;
  }

  Future<void> _showMenu(_DeviceEntry entry) async {
    final items = entry.isLan ? _lanMenuItems(entry) : _peerMenuItems(entry);
    if (items.isEmpty) return;
    final entries = items
        .map((item) => item.build(
            context,
            const MenuConfig(
                commonColor: CustomPopupMenuTheme.commonColor,
                height: CustomPopupMenuTheme.height,
                dividerHeight: CustomPopupMenuTheme.dividerHeight)))
        .expand((i) => i)
        .toList();
    await mod_menu.showMenu(
      context: context,
      position: _menuPos,
      items: entries,
      elevation: 8,
    );
  }

  Future<void> _createShortcut(String id) async {
    await bind.mainCreateShortcut(id: id);
    showToast(translate('Successful'));
  }

  Future<void> _toggleFav(String id, {required bool remove}) async {
    try {
      final favs = (await bind.mainGetFav()).toList();
      if (remove) {
        favs.remove(id);
      } else if (!favs.contains(id)) {
        favs.add(id);
      }
      await bind.mainStoreFav(favs: favs);
      bind.mainLoadFavPeers();
      await _reloadFavs();
      showToast(translate('Successful'));
    } catch (e) {
      debugPrint('toggle favorite failed: $e');
    }
  }

  Future<void> _rename(_DeviceEntry entry) async {
    final id = entry.peer!.id;
    var oldName = '';
    try {
      oldName = await bind.mainGetPeerOption(id: id, key: 'alias');
    } catch (e) {
      debugPrint('read peer alias failed: $e');
    }
    renameDialog(
      oldName: oldName,
      onSubmit: (newName) async {
        if (newName == oldName) return;
        await bind.mainSetPeerAlias(id: id, alias: newName);
        showToast(translate('Successful'));
        bind.mainLoadRecentPeers();
        bind.mainLoadFavPeers();
      },
    );
  }

  void _delete(_DeviceEntry entry) {
    final id = entry.peer!.id;
    deleteConfirmDialog(() async {
      if (_tab == _tabFav) {
        final favs = (await bind.mainGetFav()).toList();
        if (favs.remove(id)) {
          await bind.mainStoreFav(favs: favs);
          bind.mainLoadFavPeers();
        }
      } else {
        await bind.mainRemovePeer(id: id);
        bind.mainLoadRecentPeers();
      }
      await _reloadFavs();
      showToast(translate('Successful'));
    }, '删除「${entry.name}」？');
  }

  // ------------------------------------------------------- 通过多选的批量动作
  //
  // 全部复用单个动作里已有的绑定调用，没有新的数据层：
  //   删除 .... deleteConfirmDialog + bind.mainRemovePeer / bind.mainStoreFav
  //   加收藏 .. bind.mainStoreFav
  //   移出 .... bind.mainStoreFav（现有绑定没有 mainRemoveFav，收藏就是 id 列表）

  /// 选中项的 id 快照。异步流程里用快照，避免中途列表刷新导致选中集变化。
  List<String> _selectedIds() {
    final ids = gFFI.peerTabModel.selectedPeers
        .map((peer) => peer.id)
        .toList(growable: false);
    return ids;
  }

  /// 批量删除。二次确认后走与单个 [_delete] 完全一样的分支：
  /// 收藏 tab 只把设备移出收藏，其他 tab 调 [bind.mainRemovePeer] 删记录。
  void _deleteSelected() {
    final ids = _selectedIds();
    if (ids.isEmpty) return;
    deleteConfirmDialog(() async {
      if (_tab == _tabFav) {
        // 收藏 tab 下「删除」与单个删除一致：只移出收藏；_removeFavIds 内部已刷新列表。
        await _removeFavIds(ids);
      } else {
        for (final id in ids) {
          await bind.mainRemovePeer(id: id);
        }
        bind.mainLoadRecentPeers();
        await _reloadFavs();
      }
      _exitMultiSelection();
      showToast(translate('Successful'));
    }, '删除选中的 ${ids.length} 台设备？');
  }

  /// 批量添加到收藏（只在「最近」tab 显示，和旧 peer_tab_page 一致）。
  Future<void> _addSelectedToFav() async {
    final ids = _selectedIds();
    if (ids.isEmpty) return;
    try {
      final favs = (await bind.mainGetFav()).toList();
      for (final id in ids) {
        if (!favs.contains(id)) favs.add(id);
      }
      await bind.mainStoreFav(favs: favs);
      bind.mainLoadFavPeers();
      await _reloadFavs();
      _exitMultiSelection();
      showToast(translate('Successful'));
    } catch (e) {
      debugPrint('batch add favorite failed: $e');
    }
  }

  /// 批量移出收藏（只在「收藏」tab 显示）。
  Future<void> _removeSelectedFromFav() async {
    final ids = _selectedIds();
    if (ids.isEmpty) return;
    try {
      await _removeFavIds(ids);
      _exitMultiSelection();
      showToast(translate('Successful'));
    } catch (e) {
      debugPrint('batch remove favorite failed: $e');
    }
  }

  /// 收藏列表是 [bind.mainGetFav] / [bind.mainStoreFav] 维护的 id 列表，
  /// 所以"移出收藏"= 读列表、删掉这些 id、写回，和 [_toggleFav] 的 remove 分支相同。
  Future<void> _removeFavIds(List<String> ids) async {
    final favs = (await bind.mainGetFav()).toList();
    favs.removeWhere((id) => ids.contains(id));
    await bind.mainStoreFav(favs: favs);
    bind.mainLoadFavPeers();
    await _reloadFavs();
  }

  /// 批量动作做完后退出多选（[PeerTabModel.setMultiSelectionMode] 会顺带清空选中集）。
  void _exitMultiSelection() {
    if (!mounted) return;
    gFFI.peerTabModel.setMultiSelectionMode(false);
  }

  Future<void> _rdpSettings(String id) async {
    var port = '';
    var username = '';
    var password = '';
    try {
      port = await bind.mainGetPeerOption(id: id, key: 'rdp_port');
      username = await bind.mainGetPeerOption(id: id, key: 'rdp_username');
      password = await bind.mainGetPeerOption(id: id, key: 'rdp_password');
    } catch (e) {
      debugPrint('read rdp options failed: $e');
    }
    final p = TdPalette.of(context);
    final portController = TextEditingController(text: port);
    final userController = TextEditingController(text: username);
    final passController = TextEditingController(text: password);
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: p.surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: p.line),
        ),
        titleTextStyle: TdFont.panelTitle.copyWith(color: p.text),
        contentTextStyle: TdFont.body.copyWith(color: p.text2),
        title: const Text('RDP 设置'),
        content: SizedBox(
          width: 320,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TdTextField(
                controller: portController,
                label: '端口',
                hint: '3389',
                numeric: true,
              ),
              const SizedBox(height: TdSpace.formGap),
              TdTextField(controller: userController, label: '用户名'),
              const SizedBox(height: TdSpace.formGap),
              TdTextField(
                controller: passController,
                label: '密码',
                obscure: true,
              ),
              const SizedBox(height: 8),
              Text('留空则使用对方当前登录会话。',
                  style: TdFont.small.copyWith(color: p.muted)),
            ],
          ),
        ),
        actions: [
          TdButton(
            label: '取消',
            variant: TdButtonVariant.ghost,
            height: 36,
            onPressed: () => Navigator.pop(ctx),
          ),
          const SizedBox(width: 8),
          TdButton(
            label: '保存',
            height: 36,
            onPressed: () async {
              await bind.mainSetPeerOption(
                  id: id, key: 'rdp_port', value: portController.text.trim());
              await bind.mainSetPeerOption(
                  id: id,
                  key: 'rdp_username',
                  value: userController.text);
              await bind.mainSetPeerOption(
                  id: id,
                  key: 'rdp_password',
                  value: passController.text);
              showToast(translate('Successful'));
              if (ctx.mounted) Navigator.pop(ctx);
            },
          ),
        ],
      ),
    );
    portController.dispose();
    userController.dispose();
    passController.dispose();
  }

  // ------------------------------------------------------------ 视图

  @override
  Widget build(BuildContext context) {
    final p = TdPalette.of(context);
    return AnimatedBuilder(
      animation: gFFI.peerTabModel,
      builder: (context, _) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _toolbar(),
            Divider(height: 1, thickness: 1, color: p.line),
            Expanded(child: _body()),
            Divider(height: 1, thickness: 1, color: p.line),
            _footer(p),
          ],
        );
      },
    );
  }

  Widget _toolbar() {
    if (gFFI.peerTabModel.multiSelectionMode) {
      return _selectionBar(gFFI.peerTabModel.selectedPeers.length);
    }
    final p = TdPalette.of(context);
    final isBook = _tab == _tabBook;
    final isMine = _tab == _tabMine;
    // 地址簿 / 我的设备自带工具条，不显示多选、搜索 / 网格 / 排序。
    final showPeerTools = !isBook && !isMine;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              TdSegmented<int>(
                options: const [
                  (0, '最近'),
                  (1, '收藏'),
                  (2, '局域网'),
                  (3, '地址簿'),
                  (4, '我的设备'),
                ],
                value: _tab,
                onChanged: _switchTab,
              ),
              const Spacer(),
              if (_tab != _tabLan && showPeerTools)
                _iconButton(
                  tooltip: '多选',
                  icon: Icons.checklist,
                  onPressed: () => gFFI.peerTabModel.setMultiSelectionMode(true),
                ),
            ],
          ),
          // 搜索 / 网格 / 排序只服务于原来的三个本地 tab；地址簿自带工具条。
          if (showPeerTools) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: TdSearchField(
                    controller: _searchController,
                    hint: '搜索设备名或 ID',
                    onChanged: (v) => setState(() => _search = v),
                  ),
                ),
                const SizedBox(width: 6),
                _iconButton(
                  tooltip: _grid ? '列表视图' : '网格视图',
                  icon: _grid ? Icons.view_list_outlined : Icons.grid_view_outlined,
                  onPressed: _toggleGrid,
                  active: _grid,
                ),
                Theme(
                  data: Theme.of(context).copyWith(
                    hoverColor: p.hover,
                    highlightColor: Colors.transparent,
                    splashColor: Colors.transparent,
                    splashFactory: NoSplash.splashFactory,
                  ),
                  child: PopupMenuButton<String>(
                    tooltip: '排序',
                    padding: EdgeInsets.zero,
                    color: p.surface,
                    surfaceTintColor: Colors.transparent,
                    elevation: 3,
                    shape: RoundedRectangleBorder(
                      borderRadius:
                          BorderRadius.circular(TdSpace.chipRadius),
                      side: BorderSide(color: p.line),
                    ),
                    onSelected: _setSort,
                    itemBuilder: (context) => [
                      for (final value in PeerSortType.values)
                        PopupMenuItem<String>(
                          value: value,
                          height: 36,
                          child: Text(
                            _sortLabels[value] ?? value,
                            style: TdFont.body.copyWith(
                              color: _sort == value ? p.accentInk : p.text,
                              fontWeight: _sort == value
                                  ? FontWeight.w600
                                  : FontWeight.w400,
                            ),
                          ),
                        ),
                    ],
                    child: SizedBox(
                      width: 34,
                      height: 34,
                      child: Icon(Icons.sort,
                          size: 17,
                          color: _sort == PeerSortType.remoteId
                              ? p.muted
                              : p.accentInk),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _iconButton({
    required String tooltip,
    required IconData icon,
    required VoidCallback? onPressed,
    bool active = false,
  }) {
    final p = TdPalette.of(context);
    final radius = BorderRadius.circular(8);
    return Tooltip(
      message: tooltip,
      child: Material(
        color: active ? p.accentSoft : Colors.transparent,
        borderRadius: radius,
        child: InkWell(
          focusColor: Colors.transparent,
          borderRadius: radius,
          onTap: onPressed,
          splashFactory: NoSplash.splashFactory,
          highlightColor: Colors.transparent,
          hoverColor: p.hover,
          child: SizedBox(
            width: 34,
            height: 34,
            child:
                Icon(icon, size: 17, color: active ? p.accentInk : p.muted),
          ),
        ),
      ),
    );
  }

  Widget _selectionBar(int count) {
    final p = TdPalette.of(context);
    final hasSelection = count > 0;
    // 「收藏」tab 的批量动作是移出收藏，其他 tab 是加入收藏。
    final inFav = _tab == _tabFav;
    final actions = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        TdButton(
          label: inFav ? '移出收藏' : '收藏',
          icon: inFav ? Icons.star_border : Icons.star,
          variant: TdButtonVariant.ghost,
          onPressed: hasSelection
              ? (inFav ? _removeSelectedFromFav : _addSelectedToFav)
              : null,
        ),
        const SizedBox(width: 4),
        TdButton(
          label: '删除',
          icon: Icons.delete_outline,
          variant: TdButtonVariant.ghost,
          onPressed: hasSelection ? _deleteSelected : null,
        ),
      ],
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Text('已选 $count 项', style: TdFont.label.copyWith(color: p.text)),
          const SizedBox(width: 8),
          // 窗口窄的时候批量按钮横向滚动，不让整条工具条溢出。
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              reverse: true,
              child: actions,
            ),
          ),
          TextButton(
            style: TextButton.styleFrom(
              foregroundColor: p.accentInk,
              overlayColor: p.hover,
              splashFactory: NoSplash.splashFactory,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              minimumSize: const Size(0, 32),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ),
            onPressed: () => gFFI.peerTabModel.selectAll(),
            child: const Text('全选'),
          ),
          TextButton(
            style: TextButton.styleFrom(
              foregroundColor: p.accentInk,
              overlayColor: p.hover,
              splashFactory: NoSplash.splashFactory,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              minimumSize: const Size(0, 32),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ),
            onPressed: () => gFFI.peerTabModel.setMultiSelectionMode(false),
            child: const Text('完成'),
          ),
        ],
      ),
    );
  }

  Widget _body() {
    if (_tab == _tabBook) {
      return const AddressBookTab();
    }
    if (_tab == _tabMine) {
      return const MyDevicesTab();
    }
    if (_tab == _tabLan) {
      return AnimatedBuilder(
        animation: TailDeskLanDirectory.instance,
        builder: (context, _) {
          final entries = _lanEntries();
          return _grid ? _gridView(entries) : _listView(entries);
        },
      );
    }
    final peers = _tab == _tabFav ? gFFI.favoritePeersModel : gFFI.recentPeersModel;
    // 在线状态还会随局域网发现 / 云端设备心跳变化，这两路变化也要触发重建。
    return AnimatedBuilder(
      animation: Listenable.merge(
          [TailDeskLanDirectory.instance, TailDeskCloudApi.instance]),
      builder: (context, _) => ChangeNotifierProvider<Peers>.value(
        value: peers,
        child: Consumer<Peers>(
          builder: (context, model, _) {
            final visible = _visiblePeers(model.peers);
            _cacheVisible(visible);
            return _grid
                ? _gridView(visible.map(_entryOfPeer).toList())
                : _listView(visible.map(_entryOfPeer).toList());
          },
        ),
      ),
    );
  }

  Widget _listView(List<_DeviceEntry> entries) {
    if (entries.isEmpty) return _emptyState();
    _maybeAutoSelect(entries);
    return ListView.builder(
      padding: const EdgeInsets.symmetric(vertical: 6),
      itemCount: entries.length,
      itemBuilder: (context, index) {
        final entry = entries[index];
        return Column(
          children: [
            _row(entry),
            if (index != entries.length - 1) const TdDivider(),
          ],
        );
      },
    );
  }

  Widget _row(_DeviceEntry entry) {
    final p = TdPalette.of(context);
    final selected = entry.peer != null &&
        gFFI.peerTabModel.isPeerSelected(entry.peer!.id);
    final picked = widget.selectedId != null && widget.selectedId == entry.id;
    final tags = <(String, int)>[...entry.tags];
    if (selected) tags.insert(0, ('已选', TdTone.busy));
    final row = Listener(
      onPointerDown: (event) => _rememberMenuPos(event.position),
      child: DeviceListItem(
        name: entry.name,
        id: entry.id,
        online: entry.online,
        isSelf: entry.isSelf,
        tags: tags,
        onTap: () => _activate(entry),
        onMore: () => _showMenu(entry),
      ),
    );
    if (!picked) return row;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: p.accentSoft,
        borderRadius: BorderRadius.circular(8),
      ),
      child: row,
    );
  }

  Widget _gridView(List<_DeviceEntry> entries) {
    if (entries.isEmpty) return _emptyState();
    _maybeAutoSelect(entries);
    return GridView.builder(
      padding: const EdgeInsets.symmetric(horizontal: 0, vertical: 10),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 250,
        mainAxisExtent: 68,
        crossAxisSpacing: 10,
        mainAxisSpacing: 10,
      ),
      itemCount: entries.length,
      itemBuilder: (context, index) => _gridTile(entries[index]),
    );
  }

  Widget _gridTile(_DeviceEntry entry) {
    final p = TdPalette.of(context);
    final selected = entry.peer != null &&
        gFFI.peerTabModel.isPeerSelected(entry.peer!.id);
    return Material(
      color: selected ? p.accentSoft : p.surface,
      borderRadius: BorderRadius.circular(TdSpace.ctrlRadius),
      child: InkWell(
        borderRadius: BorderRadius.circular(TdSpace.ctrlRadius),
        focusColor: Colors.transparent,
        onTap: () => _activate(entry),
        splashFactory: NoSplash.splashFactory,
        highlightColor: Colors.transparent,
        hoverColor: p.hover,
        child: Listener(
          onPointerDown: (event) => _rememberMenuPos(event.position),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(TdSpace.ctrlRadius),
              border: Border.all(color: selected ? p.accentLine : p.line),
            ),
            child: Row(
              children: [
                Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    color: (entry.online ?? false) ? p.success : p.offline,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(entry.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TdFont.label.copyWith(color: p.text)),
                      const SizedBox(height: 2),
                      Text(entry.id,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TdFont.idNum.copyWith(color: p.muted)),
                    ],
                  ),
                ),
                SizedBox(
                  width: 26,
                  height: 26,
                  child: IconButton(
                    padding: EdgeInsets.zero,
                    iconSize: 16,
                    icon: Icon(Icons.more_horiz, color: p.muted),
                    onPressed: () => _showMenu(entry),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 记住按下位置，菜单从指针处弹出（与旧 peer_card 一致）。
  void _rememberMenuPos(Offset position) {
    _menuPos = RelativeRect.fromLTRB(
        position.dx, position.dy, position.dx, position.dy);
  }

  Widget _emptyState() {
    final searching = _search.trim().isNotEmpty;
    if (searching) {
      return const TdEmptyState(
        icon: Icons.search_off,
        title: '没有匹配的设备',
        hint: '换个关键词试试',
      );
    }
    switch (_tab) {
      case _tabFav:
        return const TdEmptyState(
          icon: Icons.star_border,
          title: '还没有收藏设备',
          hint: '在设备菜单里点「收藏」',
        );
      case _tabLan:
        final lan = TailDeskLanDirectory.instance;
        return TdEmptyState(
          icon: Icons.wifi_tethering,
          title: lan.searching ? '正在搜索局域网设备…' : '暂未发现局域网设备',
          hint: '确保对方在同一网段并已开启共享',
        );
      default:
        return const TdEmptyState(
          icon: Icons.history,
          title: '还没有连接记录',
          hint: '在右侧输入设备 ID 或 tc 地址连接',
        );
    }
  }

  Widget _footer(TdPalette p) {
    return Padding(
      padding: const EdgeInsets.only(top: 11),
      child: Row(
        children: [
          Icon(Icons.lock_outline, size: 13, color: p.muted),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '已配对设备可直接点击连接；其他设备需要验证码。',
              style: TdFont.small.copyWith(color: p.muted),
            ),
          ),
        ],
      ),
    );
  }
}

/// 一行设备。peer 与 lan 二选一。
class _DeviceEntry {
  final Peer? peer;
  final TailDeskLanDevice? lan;
  final String name;
  final String id;
  final bool? online;
  final bool isSelf;
  final List<(String, int)> tags;

  const _DeviceEntry({
    this.peer,
    this.lan,
    required this.name,
    required this.id,
    this.online,
    this.isSelf = false,
    this.tags = const [],
  });

  bool get isLan => lan != null;
}

/// 「我的设备」详情栏用的选中项（列表单击回调出来，供父页面展示与发起操作）。
class DeviceListCardSelection {
  final String id;
  final String name;
  final bool? online;
  final List<(String, int)> tags;
  final Peer? peer;
  final TailDeskLanDevice? lan;

  const DeviceListCardSelection({
    required this.id,
    required this.name,
    this.online,
    this.tags = const [],
    this.peer,
    this.lan,
  });

  bool get isLan => lan != null;
}
