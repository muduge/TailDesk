import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:taildesk/common.dart';
import 'package:taildesk/common/device_online.dart';
import 'package:taildesk/common/formatter/id_formatter.dart';
import 'package:taildesk/desktop/pages/taildesk_main_page.dart'
    show TailDeskMainController;
import 'package:taildesk/desktop/ui/pages/remote/device_selection.dart';
import 'package:taildesk/desktop/ui/tokens.dart';
import 'package:taildesk/desktop/ui/widgets/common.dart';
import 'package:taildesk/desktop/ui/widgets/inputs.dart';
import 'package:taildesk/models/platform_model.dart';

/// 「收藏设备」页：从旧的「我的设备」tab 里移到侧栏「远程控制」下面。
/// 数据来自 gFFI.favoritePeersModel（与旧收藏 tab 同一份数据），在线优先。
class FavoritesPage extends StatelessWidget {
  const FavoritesPage({Key? key}) : super(key: key);

  String _nameOf(dynamic peer) => peer.alias.isNotEmpty
      ? peer.alias
      : (peer.hostname.isNotEmpty ? peer.hostname : formatID(peer.id));

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const PageHeader(
          title: '收藏设备',
          subtitle: '常用设备收藏在这里，点一下直接连接',
        ),
        Expanded(
          child: AnimatedBuilder(
            animation: gFFI.favoritePeersModel,
            builder: (context, _) {
              final peers = gFFI.favoritePeersModel.peers
                  .where((e) => e.id.isNotEmpty)
                  .toList();
              peers.sort((a, b) {
                final ao = isPeerOnlineAnywhere(a), bo = isPeerOnlineAnywhere(b);
      if (ao != bo) return ao ? -1 : 1;
                return _nameOf(a)
                    .toLowerCase()
                    .compareTo(_nameOf(b).toLowerCase());
              });
              if (peers.isEmpty) {
                return const TdEmptyState(
                  icon: Icons.star_border_rounded,
                  title: '还没有收藏设备',
                  hint: '在设备列表的「更多」菜单里可以收藏常用设备',
                );
              }
              final p = TdPalette.of(context);
              return ListView.separated(
                padding: const EdgeInsets.fromLTRB(
                    TdSpace.page, 12, TdSpace.page, 24),
                itemCount: peers.length,
                separatorBuilder: (_, __) => const TdDivider(),
                itemBuilder: (context, index) {
                  final peer = peers[index];
                  return DeviceListItem(
                    name: _nameOf(peer),
                    id: peer.id,
                    online: isPeerOnlineAnywhere(peer),
                    platform: peer.platform,
                    onTap: () {
                      TailDeskDeviceSelection.instance.select(
                        id: peer.id,
                        name: _nameOf(peer),
                        platform: peer.platform,
                        online: isPeerOnlineAnywhere(peer),
                      );
                      if (Get.isRegistered<TailDeskMainController>()) {
                        Get.find<TailDeskMainController>().nav.value = 5;
                      }
                    },
                  );
                },
              );
            },
          ),
        ),
      ],
    );
  }
}
