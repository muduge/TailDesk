// 「附近设备」页：同网段自动发现，不经过服务器。
//
// 布局：页头（扫描状态胶囊）
//   ├ 「可连接的设备 (N)」设备列表 + 连接
//   ├ 「我分享给谁」局域网共享状态 / 已信任控制者（可撤销）/ 兼容地址
//   └ 「手动连接」IP:端口 输入 + 连接
//
// 数据与逻辑全部复用现有实现，本文件不含新的网络代码：
//   * 发现 .......... TailDeskLanDirectory.instance（单例，内部 3 秒轮询
//                     'taildesk-lan-peers'，retain/release 管生命周期）
//   * 共享状态 ...... 'taildesk-lan-ready'
//   * 已信任控制者 .. 'taildesk-lan-trusted'，撤销走 'taildesk-lan-forget'
//   * 兼容地址 ...... 'taildesk-lan-compat'
//   * 连接 .......... connectTailDeskInput()（与远程控制页共用同一条连接路径）
//   * 输入校验 ...... parseTailDeskConnectInput()
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import '../../../../common.dart';
import '../../../../common/taildesk_connect.dart';
import '../../../../common/taildesk_connect_target.dart';
import '../../../../models/platform_model.dart';
import '../../tokens.dart';
import '../../widgets/common.dart';
import '../../widgets/inputs.dart';

class LanPage extends StatefulWidget {
  const LanPage({Key? key}) : super(key: key);

  @override
  State<LanPage> createState() => _LanPageState();
}

class _LanPageState extends State<LanPage> {
  final _directory = TailDeskLanDirectory.instance;
  final _manual = TextEditingController();
  Timer? _timer;

  bool _loading = false;
  bool _connecting = false;
  bool _ready = false;
  List<Map<String, dynamic>> _trusted = const [];
  List<String> _compat = const [];
  String? _error;
  String? _connectError;

  @override
  void initState() {
    super.initState();
    // 发现列表由目录单例自己轮询；这里只是「借」它，离开页面就还回去。
    _directory.retain();
    _directory.addListener(_onDirectory);
    _pollHost();
    // 被控侧的三个选项没有推送，沿用旧面板的 3 秒轮询。
    _timer = Timer.periodic(const Duration(seconds: 3), (_) => _pollHost());
  }

  @override
  void dispose() {
    _timer?.cancel();
    _directory.removeListener(_onDirectory);
    _directory.release();
    _manual.dispose();
    super.dispose();
  }

  void _onDirectory() {
    if (mounted) setState(() {});
  }

  /// 读被控侧（我分享给谁）的现有选项，规则与 TailDeskLanPanel 一致。
  Future<void> _pollHost() async {
    if (_loading) return;
    _loading = true;
    try {
      final trustedJson = await bind.mainGetOption(key: 'taildesk-lan-trusted');
      final decoded = trustedJson.isEmpty
          ? <dynamic>[]
          : jsonDecode(trustedJson) as List<dynamic>;
      final trusted = <Map<String, dynamic>>[
        for (final item in decoded)
          if (item is Map) Map<String, dynamic>.from(item),
      ];
      final ready = await bind.mainGetOption(key: 'taildesk-lan-ready') == 'Y';
      final compat = <String>[];
      if (ready) {
        final compatJson = await bind.mainGetOption(key: 'taildesk-lan-compat');
        if (compatJson.isNotEmpty) {
          final raw = jsonDecode(compatJson) as List<dynamic>;
          for (final item in raw) {
            if (item is String) compat.add(item);
          }
        }
      }
      if (!mounted) return;
      setState(() {
        _trusted = trusted;
        _compat = compat;
        _ready = ready;
        _error = null;
      });
    } catch (_) {
      if (mounted) {
        setState(() =>
            _error = translate('Unable to read LAN status. Please try again'));
      }
    } finally {
      _loading = false;
    }
  }

  Future<void> _forget(Map<String, dynamic> peer) async {
    final key = peer['key'];
    if (key is! String || key.isEmpty) return;
    try {
      await bind.mainSetOption(key: 'taildesk-lan-forget', value: key);
      await _pollHost();
      if (mounted && _trusted.any((item) => item['key'] == key)) {
        setState(() =>
            _error = translate('Unable to revoke access. Please try again'));
      }
    } catch (_) {
      if (mounted) {
        setState(() =>
            _error = translate('Unable to revoke access. Please try again'));
      }
    }
  }

  /// 连接一律走 connectTailDeskInput，输入校验也用它现有的解析器。
  Future<void> _connect(String raw) async {
    if (_connecting) return;
    final target = parseTailDeskConnectInput(raw);
    if (!target.ok) {
      setState(() =>
          _connectError = translate(target.error ?? kTailDeskInvalidInput));
      return;
    }
    setState(() {
      _connecting = true;
      _connectError = null;
    });
    try {
      // 传已经解析好的 target：配对码里的密码/别名不能丢（之前传 target.id
      // 会重新解析成 tc 地址，密码被丢弃）。
      await connectTailDeskTarget(context, target);
    } catch (_) {
      if (mounted) {
        setState(() =>
            _connectError = translate('Operation failed, please try again'));
      }
    } finally {
      if (mounted) setState(() => _connecting = false);
    }
  }

  bool get _incomingOnly => bind.isIncomingOnly();

  bool get _searching => _directory.searching;

  List<TailDeskLanDevice> get _devices => _directory.devices;

  // ------------------------------------------------------------ 页头

  Widget _statusPill() {
    final count = _devices.length;
    if (_searching) {
      return const StatusPill(label: '正在扫描', tone: TdTone.busy, pulse: true);
    }
    if (count > 0) {
      return StatusPill(label: '已发现 $count 台', tone: TdTone.online);
    }
    return const StatusPill(label: '未发现设备', tone: TdTone.offline);
  }

  // ------------------------------------------------------------ 卡片一：设备

  Widget _devicesCard(TdPalette p) {
    final devices = _devices;
    return TdCard(
      title: '可连接的设备 (${devices.length})',
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (devices.isEmpty && _searching)
            ..._skeleton(p)
          else if (devices.isEmpty)
            SizedBox(
              height: 168,
              child: TdEmptyState(
                icon: Icons.wifi_tethering,
                title: '暂未发现设备',
                hint: '确保对方也在同一网段并已开启共享',
              ),
            )
          else
            for (var i = 0; i < devices.length; i++) ...[
              if (i > 0) TdDivider(),
              _deviceRow(devices[i]),
            ],
          if (_connectError != null)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(
                _connectError!,
                style: TdFont.small.copyWith(color: p.danger),
              ),
            ),
        ],
      ),
    );
  }

  Widget _deviceRow(TailDeskLanDevice device) {
    final name = device.name.isNotEmpty
        ? device.name
        : (device.ip.isNotEmpty ? device.ip : device.address);
    final subtitle = [
      if (device.ip.isNotEmpty) device.ip,
      if (device.platform.isNotEmpty) device.platform,
    ].join(' · ');
    final tags = <(String, int)>[
      device.encrypted
          ? (translate(kTailDeskEncryptedChip), TdTone.online)
          : (translate(kTailDeskCompatChip), TdTone.busy),
    ];
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
      child: Row(
        children: [
          Expanded(
            child: DeviceListItem(
              name: name,
              id: subtitle.isEmpty ? device.address : subtitle,
              online: true,
              tags: tags,
              onTap: _incomingOnly ? null : () => _connect(device.address),
            ),
          ),
          const SizedBox(width: 8),
          TdButton(
            label: '连接',
            variant: TdButtonVariant.secondary,
            height: 34,
            onPressed: (_incomingOnly || _connecting)
                ? null
                : () => _connect(device.address),
          ),
          const SizedBox(width: 8),
        ],
      ),
    );
  }

  List<Widget> _skeleton(TdPalette p) {
    Widget bar(double width, Color color) => Container(
          width: width,
          height: 10,
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(4),
          ),
        );
    return [
      for (var i = 0; i < 3; i++)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          child: Row(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: p.offline,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 14),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  bar(120, p.subtle),
                  const SizedBox(height: 8),
                  bar(76, p.lineSoft),
                ],
              ),
            ],
          ),
        ),
    ];
  }

  // ------------------------------------------------------------ 卡片二：我分享给谁

  Widget _shareCard(TdPalette p) {
    return TdCard(
      title: '我分享给谁',
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          SettingRow(
            label: '局域网共享',
            description: '同网段的人可以直接连你这台电脑，不经过服务器',
            control: Text(
              _ready ? '已就绪' : '未就绪',
              style: TdFont.body.copyWith(
                color: _ready ? p.successText : p.muted,
              ),
            ),
          ),
          TdDivider(),
          SettingRow(
            label: '已信任控制者',
            description: _trusted.isEmpty
                ? '还没有设备被授权'
                : '撤销后该设备需要重新授权',
            control: Text(
              '${_trusted.length} 台',
              style: TdFont.body.copyWith(color: p.text2),
            ),
          ),
          if (_trusted.isNotEmpty) ...[
            TdDivider(),
            for (var i = 0; i < _trusted.length; i++) ...[
              if (i > 0) TdDivider(),
              _trustedRow(_trusted[i]),
            ],
          ],
          if (_compat.isNotEmpty) ...[
            TdDivider(),
            SettingRow(
              label: '兼容地址',
              description: '给兼容 RustDesk 的客户端使用',
              control: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 280),
                child: SelectableText(
                  _compat.join(' / '),
                  textAlign: TextAlign.right,
                  style: TdFont.small.copyWith(color: p.text2),
                ),
              ),
            ),
          ],
          if (_error != null) ...[
            TdDivider(),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                  TdSpace.rowL, 10, TdSpace.rowL, 12),
              child: Text(
                _error!,
                style: TdFont.small.copyWith(color: p.danger),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _trustedRow(Map<String, dynamic> peer) {
    final rawName = peer['name'];
    final name = rawName is String && rawName.isNotEmpty ? rawName : '未知设备';
    final rawKey = peer['key'];
    final key = rawKey is String ? rawKey : '';
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
      child: Row(
        children: [
          Expanded(
            child: DeviceListItem(
              name: name,
              id: key.length > 12 ? key.substring(0, 12) : key,
              online: true,
            ),
          ),
          const SizedBox(width: 8),
          TdButton(
            label: translate('Revoke access'),
            variant: TdButtonVariant.dangerOutline,
            height: 34,
            onPressed: () => _forget(peer),
          ),
          const SizedBox(width: 8),
        ],
      ),
    );
  }

  // ------------------------------------------------------------ 卡片三：手动连接

  Widget _manualCard(TdPalette p) {
    return TdCard(
      title: '手动连接',
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          TdTextField(
            controller: _manual,
            label: 'IP:端口',
            hint: '192.168.1.10:21118',
            onSubmitted: (value) => _connect(value.trim()),
          ),
          const SizedBox(height: TdSpace.formGap),
          TdButton(
            label: '连接',
            expand: true,
            onPressed: (_incomingOnly || _connecting)
                ? null
                : () => _connect(_manual.text.trim()),
          ),
          const SizedBox(height: 10),
          Text(
            '支持 IP、IP:端口、tc 地址和 lan: 地址，走与「远程控制」页相同的连接流程',
            style: TdFont.small.copyWith(color: p.muted),
          ),
        ],
      ),
    );
  }

  // ------------------------------------------------------------ 组装

  Widget _sectionDivider(TdPalette p) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 16),
      child: Divider(height: 1, thickness: 1, color: p.line),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = TdPalette.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PageHeader(
          title: '附近设备',
          subtitle: '同网段自动发现，不经过服务器',
          trailing: _statusPill(),
        ),
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(
                TdSpace.page, 12, TdSpace.page, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (_incomingOnly) ...[
                  InfoBanner(
                    tone: TdTone.danger,
                    icon: Icons.block,
                    text: '当前为「仅被控」模式，不能主动连接其他设备',
                  ),
                  const SizedBox(height: TdSpace.block),
                ],
                _devicesCard(p),
                _sectionDivider(p),
                _shareCard(p),
                _sectionDivider(p),
                _manualCard(p),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
