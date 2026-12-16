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
///
/// 预览背景 = 被控机自己的桌面画面：第一次连接成功后由会话窗口抓一帧存到本地
/// 缓存（见 [TailDeskDeviceBg]），之后一直用这张图，一眼能分辨是哪台机器。
/// 还没有缓存时回退到原来的 Windows 壁纸图 / 其它平台渐变，并在画面上提示
/// 「首次连接后会自动截取该设备画面」。
class DeviceDetailPage extends StatefulWidget {
  const DeviceDetailPage({Key? key}) : super(key: key);

  @override
  State<DeviceDetailPage> createState() => _DeviceDetailPageState();
}

class _DeviceDetailPageState extends State<DeviceDetailPage>
    with WidgetsBindingObserver {
  Timer? _bgPollTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // 缓存目录 / 短 ID 别名表要先解析一次，完成后刷新一下页面（拿到已有背景）。
    TailDeskDeviceBg.instance.ensureReady().then((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _bgPollTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 从会话窗口切回来时刷新：那边刚抓到的背景这时才落到磁盘上。
    if (state == AppLifecycleState.resumed && mounted) {
      setState(() {});
    }
  }

  Future<void> _connect(
    BuildContext context,
    TailDeskDeviceSelection d, {
    bool isFileTransfer = false,
    bool isTerminal = false,
    bool isTcpTunneling = false,
  }) async {
    if (!d.hasSelection || d.isSelf) return;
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
      );
      _pollForBackground(d.id);
      return;
    }
    // 9 位短 ID 设备：走统一入口解析为完整 tc 地址后再连接。
    if (extractTailDeskShortId(d.id) != null) {
      await connectTailDeskTarget(
        context,
        TailDeskConnectTarget(id: d.id, kind: 'shortid'),
        isFileTransfer: isFileTransfer,
        isTerminal: isTerminal,
        isTcpTunneling: isTcpTunneling,
      );
      _pollForBackground(d.id);
      return;
    }
    await connect(
      context,
      d.id,
      isFileTransfer: isFileTransfer,
      isTerminal: isTerminal,
      isTcpTunneling: isTcpTunneling,
    );
    _pollForBackground(d.id);
  }

  /// 连接发起后短暂盯着缓存：会话窗口抓到背景图就立刻刷新预览，
  /// 免得用户从会话切回来还要等页面重建（切回窗口也会再刷新一次）。
  void _pollForBackground(String id) {
    _bgPollTimer?.cancel();
    if (id.isEmpty) return;
    var ticks = 0;
    _bgPollTimer = Timer.periodic(const Duration(seconds: 2), (timer) {
      ticks++;
      if (!mounted) {
        timer.cancel();
        return;
      }
      if (TailDeskDeviceBg.instance.readBytesSync(id) != null) {
        timer.cancel();
        setState(() {});
        return;
      }
      if (ticks >= 20) timer.cancel();
    });
  }

  Future<void> _recaptureBackground(String id, String name) async {
    await TailDeskDeviceBg.instance.remove(id);
    if (!mounted) return;
    setState(() {});
    showToast('已清除「$name」的背景缓存，下次连接该设备时会重新截取');
  }

  Future<void> _copyBackgroundPath(String id) async {
    final file = await TailDeskDeviceBg.instance.fileFor(id);
    if (!mounted) return;
    final path = file?.path ?? '（缓存目录还没准备好）';
    try {
      await Clipboard.setData(ClipboardData(text: path));
      if (!mounted) return;
      showToast('背景缓存路径已复制：$path');
    } catch (_) {
      if (!mounted) return;
      showToast('背景缓存路径：$path');
    }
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
        // 该设备自己的桌面背景（第一次连接后抓的那一帧）；没有就用回退背景。
        final Uint8List? deviceBg =
            TailDeskDeviceBg.instance.readBytesSync(d.id);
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
                        _moreMenu(p, d),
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
                                // 预览背景 = 被控机的桌面背景：有该设备的缓存
                                // 图就用它；否则 Windows 用原来的壁纸图、其它
                                // 系统用中性渐变（连接后会被真实画面替换）。
                                gradient: deviceBg != null || isWindows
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
                                image: deviceBg != null
                                    ? DecorationImage(
                                        image: MemoryImage(deviceBg),
                                        fit: BoxFit.cover,
                                      )
                                    : (isWindows
                                        ? const DecorationImage(
                                            image: AssetImage(
                                                'assets/connect_bg.jpg'),
                                            fit: BoxFit.cover,
                                          )
                                        : null),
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
                                  // 没有缓存时提示：这张背景会在首次连接后自动补上。
                                  // 本机（自己）不会走连接流程，不提示。
                                  if (deviceBg == null && !d.isSelf)
                                    Positioned(
                                      left: 12,
                                      right: 12,
                                      top: 12,
                                      child: Row(
                                        children: [
                                          _hintPill(
                                              '首次连接后会自动截取该设备画面'),
                                        ],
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
                                    primary,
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

  /// 画面左上角的小提示胶囊（深色半透明，压在背景图上也看得清）。
  Widget _hintPill(String text) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: const Color(0x59000000),
        borderRadius: BorderRadius.circular(TdSpace.chipRadius),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.photo_camera_outlined, size: 13, color: Colors.white),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TdFont.small.copyWith(
                  color: Colors.white, fontWeight: FontWeight.w500),
            ),
          ),
        ],
      ),
    );
  }

  /// 右上角「更多」：重新截取设备背景 / 复制背景缓存路径。
  Widget _moreMenu(TdPalette p, TailDeskDeviceSelection d) {
    return PopupMenuButton<String>(
      tooltip: '更多',
      padding: EdgeInsets.zero,
      icon: Icon(Icons.more_vert_rounded, size: 20, color: p.muted),
      onSelected: (value) {
        if (value == 'recapture') {
          _recaptureBackground(d.id, d.name);
        } else if (value == 'path') {
          _copyBackgroundPath(d.id);
        }
      },
      itemBuilder: (context) => <PopupMenuEntry<String>>[
        const PopupMenuItem<String>(
          value: 'recapture',
          child: Text('重新截取设备背景'),
        ),
        const PopupMenuItem<String>(
          value: 'path',
          child: Text('复制背景缓存路径'),
        ),
      ],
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
