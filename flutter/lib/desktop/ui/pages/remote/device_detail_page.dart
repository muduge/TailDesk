import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:taildesk/common.dart';
import 'package:taildesk/common/taildesk_connect.dart';
import 'package:taildesk/common/taildesk_connect_target.dart';
import 'package:taildesk/common/taildesk_device_bg.dart';
import 'package:taildesk/common/taildesk_short_id_format.dart';
import 'package:taildesk/desktop/ui/pages/remote/device_selection.dart';
import 'package:taildesk/desktop/ui/tokens.dart';
import 'package:taildesk/desktop/ui/widgets/common.dart';

/// 设备详情页（对齐 UU 的设备详情）：点侧栏/全部设备/收藏里的设备后先进这里，
/// 不再一点就直连；点中间的大预览画面（或下方动作）才真正发起连接。
/// 状态用颜色：在线 = 绿色胶囊 + 平台图标金色；离线 = 灰色胶囊 + 灰色图标。
/// 平台用图标表示（Windows / macOS / Linux / Android / iOS …）。
class DeviceDetailPage extends StatefulWidget {
  const DeviceDetailPage({Key? key}) : super(key: key);

  @override
  State<DeviceDetailPage> createState() => _DeviceDetailPageState();
}

class _DeviceDetailPageState extends State<DeviceDetailPage>
    with WidgetsBindingObserver {
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    TailDeskDeviceBg.instance.ensureReady().then((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _poll?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) setState(() {});
  }

  Future<void> _connect(
    BuildContext context,
    TailDeskDeviceSelection d, {
    bool isFileTransfer = false,
    bool isTerminal = false,
    bool isTcpTunneling = false,
    bool viewOnly = false,
  }) async {
    if (!d.hasSelection || d.isSelf) return;
    if (!isFileTransfer && !isTerminal && !isTcpTunneling) {
      final id = d.id;
      final cache = TailDeskDeviceBg.instance;
      final previous = cache.readBytesSync(id);
      _poll?.cancel();
      _poll = Timer.periodic(const Duration(seconds: 2), (timer) {
        if (d.id != id || timer.tick >= 30) timer.cancel();
        if (d.id == id && cache.readBytesSync(id) != previous) {
          timer.cancel();
          setState(() {});
        }
      });
    }
    if (d.isLan) {
      if (!d.lanEncrypted) {
        await maybeShowTailDeskCompatHint(context);
      }
      if (!context.mounted) return;
      await connectTailDeskTarget(
        context,
        TailDeskConnectTarget(id: d.id, kind: 'lan'),
        isFileTransfer: isFileTransfer,
        isTerminal: isTerminal,
        isTcpTunneling: isTcpTunneling,
        viewOnly: viewOnly,
      );
      return;
    }
    // 9 位短 ID 设备：走统一入口解析为完整 tc 地址后再连接。
    if (viewOnly || extractTailDeskShortId(d.id) != null) {
      await connectTailDeskTarget(
        context,
        TailDeskConnectTarget(id: d.id, kind: extractTailDeskShortId(d.id) == null ? 'address' : 'shortid'),
        viewOnly: viewOnly,
        isFileTransfer: isFileTransfer,
        isTerminal: isTerminal,
        isTcpTunneling: isTcpTunneling,
      );
      return;
    }
    await connect(
      context,
      d.id,
      isFileTransfer: isFileTransfer,
      isTerminal: isTerminal,
      isTcpTunneling: isTcpTunneling,
    );
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: TailDeskDeviceSelection.instance,
      builder: (context, _) {
        final p = TdPalette.of(context);
        final d = TailDeskDeviceSelection.instance;
        if (!d.hasSelection) {
          return const Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              PageHeader(
                title: '设备详情',
                subtitle: '在「我的设备」「全部设备」或「收藏设备」里选一台设备',
              ),
              Expanded(
                child: TdEmptyState(
                  icon: Icons.desktop_windows_outlined,
                  title: '还没有选择设备',
                  hint: '点一下设备，这里会显示它的详情；点预览画面即可连接',
                ),
              ),
            ],
          );
        }
        final platLabel = platformLabelFor(d.platform);
        final isWindows = d.platform.toLowerCase().startsWith('win');
        final wallpaper = TailDeskDeviceBg.instance.readBytesSync(d.id);
        final VoidCallback? primary = d.isSelf ? null : () => _connect(context, d);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(
                    TdSpace.page, 12, TdSpace.page, 24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // 标题行：状态胶囊（颜色区分在线/离线）+ 设备名 + 菜单点
                    Row(
                      children: [
                        StatusPill(
                          label: d.online ? '在线' : '离线',
                          tone: d.online ? TdTone.online : TdTone.offline,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            d.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TdFont.pageTitle
                                .copyWith(fontSize: 22, color: p.text),
                          ),
                        ),
                        if (wallpaper != null)
                          PopupMenuButton<String>(
                            onSelected: (action) async {
                              final cache = TailDeskDeviceBg.instance;
                              if (action == 'clear') {
                                await cache.remove(d.id);
                                if (mounted) setState(() {});
                              } else {
                                final file = cache.fileSync(d.id);
                                if (file == null) return;
                                await Clipboard.setData(ClipboardData(text: file.path));
                                if (mounted) showToast('壁纸缓存路径已复制');
                              }
                            },
                            itemBuilder: (_) => const [
                              PopupMenuItem(value: 'clear', child: Text('清除壁纸缓存')),
                              PopupMenuItem(value: 'copy', child: Text('复制壁纸缓存路径')),
                            ],
                          ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    // 大预览画面：点它才发起连接。
                    MouseRegion(
                      cursor: primary != null
                          ? SystemMouseCursors.click
                          : SystemMouseCursors.basic,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: primary,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Container(
                              height: 250,
                              clipBehavior: Clip.antiAlias,
                              decoration: BoxDecoration(
                                borderRadius: const BorderRadius.vertical(
                                    top: Radius.circular(12)),
                                border: Border.all(color: p.line),
                                gradient: wallpaper != null || isWindows
                                    ? null
                                    : LinearGradient(
                                        begin: Alignment.topLeft,
                                        end: Alignment.bottomRight,
                                        colors: [
                                          p.accentSoft,
                                          Color.alphaBlend(
                                              p.line, p.surface),
                                        ],
                                      ),
                                image: wallpaper != null
                                    ? DecorationImage(
                                        image: MemoryImage(wallpaper),
                                        fit: BoxFit.cover,
                                      )
                                    : isWindows
                                        ? const DecorationImage(
                                            image: AssetImage('assets/connect_bg.jpg'),
                                            fit: BoxFit.cover,
                                          )
                                        : null,
                              ),
                              child: Stack(
                                fit: StackFit.expand,
                                children: [
                                  DecoratedBox(
                                    decoration: BoxDecoration(
                                      gradient: LinearGradient(
                                        begin: Alignment.bottomCenter,
                                        end: Alignment.center,
                                        colors: [
                                          const Color(0xB3000000),
                                          Colors.transparent,
                                        ],
                                      ),
                                    ),
                                  ),
                                  Positioned(
                                    left: 16,
                                    right: 16,
                                    bottom: 14,
                                    child: Row(
                                      children: [
                                        PlatformMark(
                                          platform: d.platform,
                                          size: 18,
                                          color: Colors.white,
                                        ),
                                        const SizedBox(width: 8),
                                        Expanded(
                                          child: Text(
                                            '${platLabel.isEmpty ? '未知平台' : platLabel} · ${d.isSelf ? '这是本机' : (d.online ? '在线 · 点击画面开始远程连接' : '离线 · 点击画面仍可尝试连接')}',
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TdFont.label.copyWith(
                                                color: Colors.white,
                                                fontWeight: FontWeight.w600),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            // 预览下方的动作条（文件传输 / 远程观看 / 终端 / 端口映射）
                            Container(
                              padding:
                                  const EdgeInsets.symmetric(vertical: 8),
                              decoration: BoxDecoration(
                                color: p.surface,
                                borderRadius: const BorderRadius.vertical(
                                    bottom: Radius.circular(12)),
                                border: Border(
                                  left: BorderSide(color: p.line),
                                  right: BorderSide(color: p.line),
                                  bottom: BorderSide(color: p.line),
                                ),
                              ),
                              child: Row(
                                children: [
                                  _action(
                                    p,
                                    Icons.folder_open_outlined,
                                    '文件传输',
                                    d.isSelf
                                        ? null
                                        : () => _connect(context, d,
                                            isFileTransfer: true),
                                  ),
                                  _action(
                                    p,
                                    Icons.videocam_outlined,
                                    '远程观看',
                                    d.isSelf ? null : () => _connect(context, d, viewOnly: true),
                                  ),
                                  _action(
                                    p,
                                    Icons.terminal_rounded,
                                    '终端',
                                    d.isSelf
                                        ? null
                                        : () => _connect(context, d,
                                            isTerminal: true),
                                  ),
                                  _action(
                                    p,
                                    Icons.swap_horiz_rounded,
                                    '端口映射',
                                    d.isSelf
                                        ? null
                                        : () => _connect(context, d,
                                            isTcpTunneling: true),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 20),
                    Text('快速启动',
                        style: TdFont.label
                            .copyWith(color: p.text2, fontWeight: FontWeight.w600)),
                    const SizedBox(height: 10),
                    Container(
                      height: 140,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: p.line),
                      ),
                      alignment: Alignment.center,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 40,
                            height: 40,
                            decoration: BoxDecoration(
                                color: p.hover, shape: BoxShape.circle),
                            alignment: Alignment.center,
                            child: Icon(Icons.add_rounded,
                                size: 22, color: p.muted),
                          ),
                          const SizedBox(height: 8),
                          Text('连接后常用操作会出现在这里',
                              style:
                                  TdFont.desc.copyWith(color: p.muted)),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _action(TdPalette p, IconData icon, String label, VoidCallback? onTap) {
    final enabled = onTap != null;
    return Expanded(
      child: MouseRegion(
        cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 20, color: enabled ? p.text2 : p.offline),
              const SizedBox(height: 4),
              Text(label,
                  style: TdFont.desc
                      .copyWith(color: enabled ? p.text2 : p.offline)),
            ],
          ),
        ),
      ),
    );
  }
}
