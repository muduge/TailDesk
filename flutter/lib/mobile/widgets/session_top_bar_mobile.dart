import 'dart:async';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:taildesk/common.dart';
import 'package:taildesk/common/shared_state.dart';
import 'package:taildesk/common/widgets/session_control_center.dart';
import 'package:taildesk/common/widgets/session_ui.dart';
import 'package:taildesk/consts.dart';
import 'package:taildesk/models/model.dart';
import 'package:taildesk/models/platform_model.dart';

/// 移动端会话顶部栏（Android / iOS）。
///
/// 手机（窄屏）：只留会话名 + 信号 + 计时 + 控制中心按钮，隐藏品牌标与
/// 窗口键；平板（≥600dp）：与桌面一致，多显示显示器名与「控制中心」文字。
class MobileSessionTopBar extends StatefulWidget {
  final String id;
  final FFI ffi;
  final bool compact;
  final VoidCallback? onKeyboard;
  final VoidCallback? onActions;
  final bool controlCenterOpen;
  final VoidCallback onOpenControlCenter;
  final Duration Function()? sessionDuration;

  const MobileSessionTopBar({
    Key? key,
    required this.id,
    required this.ffi,
    required this.onOpenControlCenter,
    this.compact = false,
    this.onKeyboard,
    this.onActions,
    this.controlCenterOpen = false,
    this.sessionDuration,
  }) : super(key: key);

  @override
  State<MobileSessionTopBar> createState() => _MobileSessionTopBarState();
}

class _MobileSessionTopBarState extends State<MobileSessionTopBar> {
  final Stopwatch _stopwatch = Stopwatch()..start();
  Timer? _ticker;

  double get _height => widget.compact ? 44 : 38;

  @override
  void initState() {
    super.initState();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  Duration get _elapsed =>
      widget.sessionDuration?.call() ?? _stopwatch.elapsed;

  int? get _delay {
    final raw = widget.ffi.qualityMonitorModel.data.delay;
    if (raw == null) return null;
    final m = RegExp(r'[0-9]+(?:\.[0-9]+)?').firstMatch(raw);
    if (m == null) return null;
    return double.tryParse(m.group(0)!)?.round();
  }

  String? get _monitor {
    final pi = widget.ffi.ffiModel.pi;
    if (!pi.isSet.isTrue || pi.displays.length < 2) return null;
    final cur = CurrentDisplayState.find(widget.id).value;
    if (cur == kAllDisplayValue) return '全部';
    if (cur >= 0) return '显示器 ${cur + 1}';
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final name = getDesktopTabLabel(
        widget.id, bind.mainGetPeerOptionSync(id: widget.id, key: 'alias'));
    final conn = ConnectionTypeState.find(widget.id);
    return Container(
      height: _height,
      padding: EdgeInsets.only(left: widget.compact ? 10 : 12, right: 6),
      decoration: const BoxDecoration(
        color: SessionColors.bar,
        border: Border(bottom: BorderSide(color: Color(0x0FFFFFFF))),
      ),
      child: Row(
        children: [
          if (!widget.compact) ...[
            loadIcon(16),
            const SizedBox(width: 7),
            const Text('TailDesk',
                style: TextStyle(fontSize: 12, color: Color(0x80FFFFFF))),
            const SizedBox(width: 7),
          ],
          Flexible(
            child: Obx(() {
              final monitor = _monitor;
              return Container(
                height: widget.compact ? 26 : 24,
                padding: const EdgeInsets.symmetric(horizontal: 9),
                decoration: BoxDecoration(
                  color: SessionColors.control,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.desktop_windows_outlined,
                        size: 13, color: Color(0x99FFFFFF)),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        name,
                        style: const TextStyle(
                            fontSize: 12, color: Color(0xEBFFFFFF)),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (monitor != null) ...[
                      const SizedBox(width: 4),
                      Text('· $monitor',
                          style: const TextStyle(
                              fontSize: 11, color: Color(0x99FFFFFF))),
                    ],
                  ],
                ),
              );
            }),
          ),
          const Spacer(),
          Tooltip(
            message: _pathTooltip(conn),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: SessionSignalBars(delayMs: _delay),
            ),
          ),
          const SizedBox(width: 6),
          Text(
            formatSessionElapsed(_elapsed),
            style: sessionMono(12, color: const Color(0xB8FFFFFF)),
          ),
          const SizedBox(width: 8),
          if (widget.onKeyboard != null)
            IconButton(
              tooltip: '键盘',
              onPressed: widget.onKeyboard,
              icon: const Icon(Icons.keyboard_outlined, color: Colors.white, size: 20),
            ),
          if (widget.onActions != null)
            IconButton(
              tooltip: '操作',
              onPressed: widget.onActions,
              icon: const Icon(Icons.tune, color: Colors.white, size: 20),
            ),
          _MobileControlCenterButton(
            compact: widget.compact,
            active: widget.controlCenterOpen,
            onTap: widget.onOpenControlCenter,
          ),
          const SizedBox(width: 4),
        ],
      ),
    );
  }

  String _pathTooltip(ConnectionType conn) {
    final label = tailDeskConnectionLabel(conn.stream_type.value);
    final path = label == null ? '—' : translate(label);
    final delay = _delay == null ? '—' : '${_delay}ms';
    final pi = widget.ffi.ffiModel.pi;
    var res = '—';
    final cur = pi.currentDisplay;
    if (cur == kAllDisplayValue) {
      res = '多屏';
    } else if (cur >= 0 && cur < pi.displays.length) {
      res = '${pi.displays[cur].width}x${pi.displays[cur].height}';
    }
    return '$path · $delay · $res';
  }
}

class _MobileControlCenterButton extends StatelessWidget {
  final bool compact;
  final bool active;
  final VoidCallback onTap;

  const _MobileControlCenterButton({
    Key? key,
    required this.compact,
    required this.active,
    required this.onTap,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        // 触控目标 ≥44px：外层留白 + 视觉胶囊 26px。
        height: 44,
        alignment: Alignment.center,
        child: Container(
          height: 26,
          padding: EdgeInsets.symmetric(horizontal: compact ? 8 : 10),
          decoration: BoxDecoration(
            color: active ? SessionColors.accentStrong : SessionColors.accentSoft,
            borderRadius: BorderRadius.circular(7),
            border: Border.all(
              color: active
                  ? const Color(0x8CEFB348)
                  : const Color(0x47EFB348),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.settings,
                  size: 14, color: SessionColors.accent),
              if (!compact) ...[
                const SizedBox(width: 6),
                const Text('控制中心',
                    style: TextStyle(
                        fontSize: 12, color: SessionColors.accent)),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
