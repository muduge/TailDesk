import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:taildesk/desktop/ui/tokens.dart';

/// 会话状态卡的配色：会话窗口用深色玻璃，其他场景跟随浅色/深色主题。
class SessionStateCardColors {
  const SessionStateCardColors({
    required this.background,
    required this.border,
    required this.text,
    required this.subText,
    required this.secondaryBackground,
    required this.secondaryBorder,
    required this.primary,
    required this.onPrimary,
    required this.danger,
    required this.warn,
  });

  final Color background;
  final Color border;
  final Color text;
  final Color subText;
  final Color secondaryBackground;
  final Color secondaryBorder;
  final Color primary;
  final Color onPrimary;
  final Color danger;
  final Color warn;

  static SessionStateCardColors of(BuildContext context) {
    final palette = TdPalette.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    return SessionStateCardColors(
      // 设计稿：毛玻璃深色 rgba(24,21,18,.96) + 1px rgba(255,255,255,.09)
      background: dark ? const Color(0xF5181512) : palette.surface,
      border: dark ? const Color(0x17FFFFFF) : palette.line,
      text: dark ? const Color(0xFFF2F3F5) : palette.text,
      subText: dark ? const Color(0xFFA6ABB5) : palette.muted,
      secondaryBackground:
          dark ? const Color(0x12FFFFFF) : const Color(0x0F0F172A),
      secondaryBorder: dark ? const Color(0x1FFFFFFF) : palette.lineStrong,
      primary: palette.primary,
      onPrimary: palette.onPrimary,
      danger: palette.danger,
      warn: palette.warn,
    );
  }

  /// 状态卡固定使用的深色毛玻璃配色：会话窗口（黑底）与登录/更新等
  /// 浅色页面都能看清，不随应用明暗主题变成白底。
  static const SessionStateCardColors dark = SessionStateCardColors(
    background: Color(0xF5181512),
    border: Color(0x17FFFFFF),
    text: Color(0xFFF2F3F5),
    subText: Color(0xFFA6ABB5),
    secondaryBackground: Color(0x12FFFFFF),
    secondaryBorder: Color(0x1FFFFFFF),
    primary: Color(0xFFEFB348),
    onPrimary: Color(0xFF33250A),
    danger: Color(0xFFF87171),
    warn: Color(0xFFFBBF24),
  );
}

/// 卡片上的一个动作。卡片最多显示两个，[countdown] 非空时按秒倒数，
/// 与原有对话框里的倒计时按钮保持同样的行为（倒数到 0 不自动触发，除非
/// [submitOnTimeout] 为真）。
class SessionStateAction {
  const SessionStateAction({
    required this.label,
    this.onPressed,
    this.primary = false,
    this.countdown,
    this.submitOnTimeout = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final bool primary;
  final int? countdown;
  final bool submitOnTimeout;
}

/// 画面中央的极简状态卡：一行状态 + 0~2 个动作。
///
/// 宽度取 `min(上限, 屏宽 - 48)`，上限桌面 260、触屏 320；
/// 触屏按钮高度 44，桌面 28。高度不写死，桌面默认约 92。
class SessionStateCard extends StatelessWidget {
  const SessionStateCard({
    super.key,
    required this.title,
    this.subtitle,
    this.leading,
    this.actions = const [],
    this.customActions,
    this.colors,
  });

  final String title;
  final String? subtitle;

  /// 状态图标（转圈 / 感叹号 / 圆点）。为空时只显示文字。
  final Widget? leading;
  final List<SessionStateAction> actions;

  /// 已经构造好的按钮（例如沿用旧对话框的按钮），优先于 [actions]。
  final List<Widget>? customActions;
  final SessionStateCardColors? colors;

  static bool isTouchPlatform(BuildContext context) {
    final platform = Theme.of(context).platform;
    return platform == TargetPlatform.android || platform == TargetPlatform.iOS;
  }

  /// 卡片宽度：桌面 260，触屏 320，都不超过 `屏宽 - 48`。
  static double resolveWidth(BuildContext context) {
    final screenWidth = MediaQuery.of(context).size.width;
    final maxWidth = isTouchPlatform(context) ? 320.0 : 260.0;
    return max(120.0, min(maxWidth, screenWidth - 48));
  }

  @override
  Widget build(BuildContext context) {
    final c = colors ?? SessionStateCardColors.of(context);
    final touch = isTouchPlatform(context);
    final width = resolveWidth(context);

    // overlay 里没有 Material 祖先，按钮需要它，否则会报 No Material widget。
    return Material(
      type: MaterialType.transparency,
      child: Container(
        width: width,
        padding: EdgeInsets.symmetric(
          horizontal: touch ? 18 : 16,
          vertical: touch ? 18 : 16,
        ),
        decoration: BoxDecoration(
          color: c.background,
          borderRadius: BorderRadius.circular(13),
          border: Border.all(color: c.border, width: 1),
          boxShadow: const [
            BoxShadow(
              color: Color(0x66000000),
              blurRadius: 24,
              offset: Offset(0, 8),
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                if (leading != null) ...[
                  leading!,
                  const SizedBox(width: 10),
                ],
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: c.text,
                      fontSize: touch ? 15 : 14,
                      fontWeight: FontWeight.w500,
                      height: 1.35,
                    ),
                  ),
                ),
              ],
            ),
            if (subtitle != null && subtitle!.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                subtitle!,
                // 断线原因往往比较长，之前 2 行会把关键信息截断；放宽到 6 行。
                maxLines: 6,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: c.subText,
                  fontSize: 12,
                  height: 1.35,
                ),
              ),
            ],
            if (customActions != null && customActions!.isNotEmpty) ...[
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: customActions!,
              ),
            ] else if (actions.isNotEmpty) ...[
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final action in actions)
                    _SessionCardButton(
                      action: action,
                      colors: c,
                      touch: touch,
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _SessionCardButton extends StatefulWidget {
  const _SessionCardButton({
    required this.action,
    required this.colors,
    required this.touch,
  });

  final SessionStateAction action;
  final SessionStateCardColors colors;
  final bool touch;

  @override
  State<_SessionCardButton> createState() => _SessionCardButtonState();
}

class _SessionCardButtonState extends State<_SessionCardButton> {
  Timer? _timer;
  int _left = 0;
  bool _fired = false;

  @override
  void initState() {
    super.initState();
    _left = widget.action.countdown ?? 0;
    if (_left > 0) {
      _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
        if (!mounted) {
          timer.cancel();
          return;
        }
        if (_left <= 1) {
          timer.cancel();
          setState(() => _left = 0);
          if (widget.action.submitOnTimeout) {
            _fire();
          }
        } else {
          setState(() => _left--);
        }
      });
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _fire() {
    if (_fired) return;
    _fired = true;
    widget.action.onPressed?.call();
  }

  @override
  Widget build(BuildContext context) {
    final action = widget.action;
    final c = widget.colors;
    final primary = action.primary;
    final label = _left > 0 ? '${action.label} (${_left}s)' : action.label;
    final height = widget.touch ? 44.0 : 28.0;

    return SizedBox(
      height: height,
      child: TextButton(
        style: TextButton.styleFrom(
          backgroundColor: primary ? c.primary : c.secondaryBackground,
          foregroundColor: primary ? c.onPrimary : c.text,
          disabledBackgroundColor: primary ? c.primary : c.secondaryBackground,
          disabledForegroundColor:
              (primary ? c.onPrimary : c.text).withOpacity(0.5),
          padding: const EdgeInsets.symmetric(horizontal: 14),
          minimumSize: Size(0, height),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(9),
            side: primary
                ? BorderSide.none
                : BorderSide(color: c.secondaryBorder),
          ),
          textStyle: TextStyle(
            fontSize: widget.touch ? 14 : 13,
            fontWeight: FontWeight.w600,
          ),
        ),
        onPressed: _fired ? null : _fire,
        child: Text(label),
      ),
    );
  }
}

/// 状态圆点：断线用红点，慢网用琥珀点。
class SessionStateDot extends StatelessWidget {
  const SessionStateDot({super.key, required this.color, this.size = 8});

  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(color: color, shape: BoxShape.circle),
    );
  }
}

/// 转圈图标，尺寸固定，避免卡片在窄屏上跳动。
class SessionStateSpinner extends StatelessWidget {
  const SessionStateSpinner({super.key, required this.color, this.size = 16});

  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: CircularProgressIndicator(strokeWidth: 2, color: color),
    );
  }
}

/// 把卡片居中放进 overlay，并保留 Esc 触发 [onCancel] 的键盘行为。
class SessionStateCardOverlay extends StatefulWidget {
  const SessionStateCardOverlay({
    super.key,
    required this.child,
    this.onCancel,
  });

  final Widget child;
  final VoidCallback? onCancel;

  @override
  State<SessionStateCardOverlay> createState() =>
      _SessionStateCardOverlayState();
}

class _SessionStateCardOverlayState extends State<SessionStateCardOverlay> {
  final FocusScopeNode _focusNode = FocusScopeNode();

  @override
  void initState() {
    super.initState();
    // 只请求一次焦点，避免每帧抢占。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_focusNode.hasFocus) {
        _focusNode.requestFocus();
      }
    });
  }

  @override
  void dispose() {
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FocusScope(
      node: _focusNode,
      autofocus: true,
      onKey: (node, key) {
        if (widget.onCancel != null &&
            key.logicalKey == LogicalKeyboardKey.escape) {
          if (key is KeyDownEvent) {
            widget.onCancel?.call();
          }
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      // 必须是全屏浮层：卡片只占中间一小块，其余区域保持透明/由遮罩层
      // 绘制，不能把卡片当成整窗内容拉伸。
      child: SizedBox.expand(
        child: Center(child: widget.child),
      ),
    );
  }
}
