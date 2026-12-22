import 'package:flutter/material.dart';
import 'package:taildesk/desktop/ui/pages/host/host_status.dart';
import 'package:taildesk/desktop/ui/pages/remote/connect_panel.dart';
import 'package:taildesk/desktop/ui/tokens.dart';
import 'package:taildesk/desktop/ui/widgets/common.dart';

/// 远程控制页（「开始协助」）：只负责发起连接。
///
/// 对齐 UU 远程的分法：「远程控制」= 连接一台设备；设备列表（最近/收藏/
/// 局域网/地址簿/我的设备）挪到了单独的「我的设备」页。
/// 页头状态胶囊读 [TailDeskHostStatus]（被控页每秒轮询写入），
/// 与被控页显示同一份状态，不再自己读一次地址算「未共享」。
class RemotePage extends StatelessWidget {
  /// 仅移动壳传入：连接面板显示「扫一扫」按钮（桌面不传，不影响桌面布局）。
  final Future<void> Function()? onScan;

  const RemotePage({Key? key, this.onScan}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PageHeader(
          title: '远程控制',
          subtitle: '填写对方的连接地址或配对码，发起远程协助',
          trailing: AnimatedBuilder(
            animation: TailDeskHostStatus.current,
            builder: (context, _) {
              final spec = TailDeskHostStatus.current.value;
              if (spec.$1.isEmpty) return const SizedBox.shrink();
              return StatusPill(label: spec.$1, tone: spec.$2);
            },
          ),
        ),
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(
                TdSpace.page, 12, TdSpace.page, 24),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
                  // ConnectPanel 内部用 Spacer 把「连接」按钮压到下面，需要确定高度。
                  child:
                      SizedBox(height: 380, child: ConnectPanel(onScan: onScan)),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
