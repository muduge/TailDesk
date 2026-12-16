import 'dart:async';

import 'package:flutter/material.dart';
import 'package:taildesk/common/taildesk_connect.dart';
import 'package:taildesk/desktop/cloud/taildesk_cloud_api.dart';
import 'package:taildesk/desktop/ui/pages/remote/account_dialog.dart';
import 'package:taildesk/desktop/ui/tokens.dart';
import 'package:taildesk/desktop/ui/widgets/common.dart';
import 'package:taildesk/desktop/ui/widgets/inputs.dart';

/// 设备列表卡里的「我的设备」tab。
///
/// 登录后从 `GET /api/devices` 拉取本账号下上报过心跳的设备；
/// 每一行复用 [DeviceListItem]，右侧「连接」沿用 [connectTailDeskInput]。
class MyDevicesTab extends StatefulWidget {
  const MyDevicesTab({Key? key}) : super(key: key);

  @override
  State<MyDevicesTab> createState() => _MyDevicesTabState();
}

class _MyDevicesTabState extends State<MyDevicesTab> {
  /// 超过这个时长（毫秒）没收到心跳就显示离线；与后端的在线口径对应。
  static const int onlineWindowMs = 120000;

  TailDeskCloudApi get _api => TailDeskCloudApi.instance;

  List<CloudDevice> _items = const [];
  bool _loading = false;
  String _error = '';

  /// 每次发起请求自增，用来丢弃退出登录 / 切换账号后的过期响应。
  int _generation = 0;

  /// 在线状态在 build 时按 `DateTime.now()` 计算，定时重建让状态随时间刷新。
  Timer? _onlineTimer;

  @override
  void initState() {
    super.initState();
    _api.addListener(_onAuthChanged);
    _onlineTimer = Timer.periodic(const Duration(seconds: 45), (_) {
      if (!mounted) return;
      setState(() {});
    });
    if (_api.isLoggedIn) {
      _load();
    }
  }

  @override
  void dispose() {
    _onlineTimer?.cancel();
    _api.removeListener(_onAuthChanged);
    super.dispose();
  }

  void _onAuthChanged() {
    if (!mounted) return;
    if (_api.isLoggedIn) {
      _load();
    } else {
      _generation++;
      setState(() {
        _items = const [];
        _loading = false;
        _error = '';
      });
    }
  }

  // ------------------------------------------------------------ 数据

  Future<void> _load() async {
    if (!_api.isLoggedIn) {
      _generation++;
      if (mounted) {
        setState(() {
          _items = const [];
          _loading = false;
          _error = '';
        });
      }
      return;
    }
    final gen = ++_generation;
    setState(() {
      _loading = true;
      _error = '';
    });
    try {
      final items = await _api.listDevices();
      if (!mounted || gen != _generation) return;
      setState(() {
        _items = items;
        _loading = false;
      });
    } on TailDeskCloudException catch (e) {
      if (!mounted || gen != _generation) return;
      setState(() {
        _loading = false;
        _error = _api.isLoggedIn ? e.message : '';
        if (!_api.isLoggedIn) _items = const [];
      });
    } catch (e) {
      if (!mounted || gen != _generation) return;
      setState(() {
        _loading = false;
        _error = '加载失败：$e';
      });
    }
  }

  // ------------------------------------------------------------ 动作

  Future<void> _connect(CloudDevice item) async {
    await connectTailDeskInput(context, item.deviceId);
  }

  // ------------------------------------------------------------ 视图

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _api,
      builder: (context, _) {
        if (!_api.isLoggedIn) return _loggedOutView();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _toolbar(),
            Expanded(child: _content()),
          ],
        );
      },
    );
  }

  Widget _loggedOutView() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: TdEmptyState(
          icon: Icons.devices_outlined,
          title: '登录后查看账号下的设备',
          hint: '本机会定时上报心跳，登录后即可在设备列表中看到',
          action: TdButton(
            label: '登录 / 注册',
            icon: Icons.login,
            variant: TdButtonVariant.secondary,
            onPressed: () => showAccountDialog(context),
          ),
        ),
      ),
    );
  }

  Widget _toolbar() {
    final p = TdPalette.of(context);
    final count = _items.length;
    return Padding(
      padding: const EdgeInsets.fromLTRB(0, 10, 0, 8),
      child: Row(
        children: [
          Expanded(
            child: Text(
              count > 0 ? '我的设备 · $count 台' : '我的设备',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TdFont.desc.copyWith(color: p.muted),
            ),
          ),
          TdButton(
            label: '刷新',
            icon: Icons.refresh,
            variant: TdButtonVariant.ghost,
            height: 32,
            onPressed: _loading ? null : _load,
          ),
        ],
      ),
    );
  }

  Widget _content() {
    final p = TdPalette.of(context);
    if (_loading && _items.isEmpty) {
      return Center(
        child: SizedBox(
          width: 22,
          height: 22,
          child: CircularProgressIndicator(strokeWidth: 2, color: p.accent),
        ),
      );
    }
    if (_error.isNotEmpty && _items.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: TdEmptyState(
            icon: Icons.cloud_off,
            title: '加载失败',
            hint: _error,
            action: TdButton(
              label: '重试',
              variant: TdButtonVariant.secondary,
              onPressed: _loading ? null : _load,
            ),
          ),
        ),
      );
    }
    if (_items.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: TdEmptyState(
            icon: Icons.devices_outlined,
            title: '账号下还没有设备',
            hint: '本机会定时上报心跳，稍后点「刷新」看看',
            action: TdButton(
              label: '刷新',
              icon: Icons.refresh,
              variant: TdButtonVariant.secondary,
              onPressed: _loading ? null : _load,
            ),
          ),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_loading)
          LinearProgressIndicator(
            minHeight: 2,
            color: p.accent,
            backgroundColor: p.lineSoft,
          ),
        if (_error.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(0, 8, 0, 0),
            child: InfoBanner(
              text: _error,
              tone: TdTone.danger,
              icon: Icons.error_outline,
            ),
          ),
        Expanded(
          child: ListView.separated(
            padding: const EdgeInsets.symmetric(vertical: 4),
            itemCount: _items.length,
            separatorBuilder: (_, __) => const TdDivider(),
            itemBuilder: (context, index) => _row(_items[index]),
          ),
        ),
      ],
    );
  }

  Widget _row(CloudDevice item) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final online = item.lastSeen > 0 && now - item.lastSeen < onlineWindowMs;
    final name = item.name.trim();
    final title = name.isEmpty ? item.deviceId : name;
    final platform = item.platform.trim();
    final tags = <(String, int)>[
      if (platform.isNotEmpty) (platform, TdTone.neutral),
      (online ? '在线' : '离线', online ? TdTone.online : TdTone.offline),
    ];
    return Row(
      children: [
        Expanded(
          child: DeviceListItem(
            name: title,
            id: item.deviceId,
            online: online,
            tags: tags,
            onTap: () => _connect(item),
          ),
        ),
        TdButton(
          label: '连接',
          variant: TdButtonVariant.secondary,
          height: 32,
          onPressed: () => _connect(item),
        ),
        const SizedBox(width: 8),
      ],
    );
  }
}
