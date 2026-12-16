import 'package:flutter/material.dart';
import 'package:taildesk/common.dart';
import 'package:taildesk/desktop/ui/pages/remote/device_list_card.dart';
import 'package:taildesk/desktop/ui/tokens.dart';
import 'package:taildesk/desktop/ui/widgets/common.dart';
import 'package:taildesk/models/platform_model.dart';

/// 我的设备页：最近连接 / 收藏 / 局域网 / 地址簿 / 云端「我的设备」。
///
/// 整页就是一张整宽的设备列表（DeviceListCard），内部自己滚动。
/// 侧栏另有「我的设备」分组（最近设备的快捷入口，点一下直接连接）。
class DeviceListPage extends StatefulWidget {
  const DeviceListPage({Key? key}) : super(key: key);

  @override
  State<DeviceListPage> createState() => _DeviceListPageState();
}

class _DeviceListPageState extends State<DeviceListPage> {
  String _myId = '';

  @override
  void initState() {
    super.initState();
    _loadMyId();
  }

  Future<void> _loadMyId() async {
    var id = '';
    try {
      id = (await bind.mainGetOption(key: 'tailcat-addr')).trim();
    } catch (e) {
      debugPrint('load my id failed: $e');
    }
    if (!mounted) return;
    setState(() => _myId = id);
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const PageHeader(
          title: '我的设备',
          subtitle: '最近连接、收藏、局域网与云端设备',
        ),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
                TdSpace.page, 12, TdSpace.page, 24),
            child: DeviceListCard(myId: _myId),
          ),
        ),
      ],
    );
  }
}
