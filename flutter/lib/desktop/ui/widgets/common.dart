import 'package:flutter/material.dart';

import '../tokens.dart';

/// 状态胶囊。用在页头显示"本地服务就绪"这类运行状态。
class TdTone { 
  static const online = 0;
  static const offline = 1;
  static const busy = 2;
  static const danger = 3;
  static const neutral = 4;
}

class StatusPill extends StatelessWidget {
  final String label;
  final int tone;
  // 保留 pulse 参数仅用于 API 兼容；新规范不允许呼吸/发光动画，已忽略。
  final bool pulse;
  final VoidCallback? onTap;

  const StatusPill({
    Key? key,
    required this.label,
    this.tone = TdTone.neutral,
    this.pulse = false,
    this.onTap,
  }) : super(key: key);

  (Color dot, Color fg, Color bg) _colors(TdPalette p) {
    switch (tone) {
      case TdTone.online:
        return (p.success, p.successText, p.successBg);
      case TdTone.busy:
        return (p.warn, p.warnText, p.warnBg);
      case TdTone.danger:
        return (p.danger, p.danger, p.dangerBg);
      case TdTone.offline:
        return (p.offline, p.muted, p.subtle);
      default:
        return (p.muted, p.text2, p.subtle);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = TdPalette.of(context);
    final (dot, fg, bg) = _colors(p);
    final showDot = tone != TdTone.neutral;
    final border = (tone == TdTone.neutral || tone == TdTone.offline)
        ? p.line
        : dot.withOpacity(0.30);
    final radius = BorderRadius.circular(TdSpace.tagRadius);

    final child = Container(
      height: 24,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: radius,
        border: Border.all(color: border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (showDot) ...[
            Container(
              width: 6,
              height: 6,
              decoration: BoxDecoration(color: dot, shape: BoxShape.circle),
            ),
            const SizedBox(width: 6),
          ],
          Text(label,
              style: TdFont.pill.copyWith(color: fg)),
        ],
      ),
    );

    if (onTap == null) return child;
    return InkWell(
      focusColor: Colors.transparent,
      borderRadius: radius,
      onTap: onTap,
      splashFactory: NoSplash.splashFactory,
      highlightColor: Colors.transparent,
      hoverColor: Colors.transparent,
      child: child,
    );
  }
}

/// 页头：大标题 + 副标题 + 右侧可选控件（通常是状态胶囊）。
class PageHeader extends StatelessWidget {
  final String title;
  final String? subtitle;
  final Widget? trailing;

  const PageHeader({
    Key? key,
    required this.title,
    this.subtitle,
    this.trailing,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final p = TdPalette.of(context);
    return Container(
      constraints: const BoxConstraints(minHeight: TdSpace.headerH),
      padding: const EdgeInsets.fromLTRB(
          TdSpace.page, TdSpace.pageTop, TdSpace.page, 0),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title,
                    style: TdFont.pageTitle.copyWith(color: p.text)),
                if (subtitle != null) ...[
                  const SizedBox(height: 6),
                  Text(subtitle!,
                      style: TdFont.pageSub.copyWith(color: p.text2)),
                ],
              ],
            ),
          ),
          if (trailing != null) trailing!,
        ],
      ),
    );
  }
}

/// 纸卡内分区。默认透明无边框无圆角（flat = true），只保留标题 + 内容结构；
/// 标题可选，右侧可放一个操作。传 `flat: false` 时仍是白底 + hairline 小卡。
class TdCard extends StatelessWidget {
  final String? title;
  final Widget? trailing;
  final Widget child;
  final EdgeInsets? padding;
  final bool dense;
  final bool flat;

  const TdCard({
    Key? key,
    this.title,
    this.trailing,
    required this.child,
    this.padding,
    this.dense = false,
    this.flat = true,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final p = TdPalette.of(context);
    final pad = padding ??
        EdgeInsets.fromLTRB(
          TdSpace.cardPad,
          dense ? 14 : TdSpace.cardPad,
          TdSpace.cardPad,
          dense ? 14 : TdSpace.cardPad,
        );
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (title != null)
          Padding(
            padding: EdgeInsets.fromLTRB(
                pad.left, dense ? 8 : 12, pad.right, 0),
            child: Row(
              children: [
                Expanded(
                  child: Text(title!,
                      style: TdFont.panelTitle.copyWith(color: p.text)),
                ),
                if (trailing != null) trailing!,
              ],
            ),
          ),
        if (title != null) const SizedBox(height: TdSpace.cardTitleGap),
        Padding(padding: pad, child: child),
      ],
    );
    if (flat) return content;
    return Container(
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(TdSpace.chipRadius),
        border: Border.all(color: p.line),
      ),
      child: content,
    );
  }
}

/// 设置行：左边标签（+可选说明），右边控件。整行可点。
class SettingRow extends StatelessWidget {
  final String label;
  final String? description;
  final Widget control;
  final bool enabled;
  final VoidCallback? onTap;
  final bool danger;

  const SettingRow({
    Key? key,
    required this.label,
    this.description,
    required this.control,
    this.enabled = true,
    this.onTap,
    this.danger = false,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final p = TdPalette.of(context);
    final color = !enabled
        ? p.disabled
        : (danger ? p.danger : p.text);

    final row = Padding(
      padding: const EdgeInsets.symmetric(
          horizontal: TdSpace.rowL, vertical: TdSpace.rowV2),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: TdFont.label.copyWith(color: color)),
                if (description != null) ...[
                  const SizedBox(height: 3),
                  Text(description!,
                      style: TdFont.desc.copyWith(
                          color: enabled ? p.text2 : p.disabled)),
                ],
              ],
            ),
          ),
          const SizedBox(width: 16),
          control,
        ],
      ),
    );

    if (onTap == null || !enabled) return row;
    return InkWell(
      focusColor: Colors.transparent,
      onTap: onTap,
      splashFactory: NoSplash.splashFactory,
      highlightColor: Colors.transparent,
      hoverColor: p.hover,
      child: row,
    );
  }
}

/// 横向发丝分隔线（左右内缩，和分区标题文字对齐）。
class TdDivider extends StatelessWidget {
  const TdDivider({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final p = TdPalette.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: TdSpace.rowL),
      child: Divider(height: 1, thickness: 1, color: p.line),
    );
  }
}

/// 竖向虚线分隔（纸卡内第二栏左缘用）。宽 1，4 实 4 虚，高度由父级决定。
class TdVerticalDashedDivider extends StatelessWidget {
  final Color color;

  const TdVerticalDashedDivider({
    Key? key,
    this.color = const Color(0x290F172A),
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 1,
      height: double.infinity,
      child: CustomPaint(painter: _VerticalDashedPainter(color)),
    );
  }
}

class _VerticalDashedPainter extends CustomPainter {
  _VerticalDashedPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1
      ..style = PaintingStyle.stroke;
    const dash = 4.0;
    const gap = 4.0;
    double y = 0;
    while (y < size.height) {
      final end = (y + dash).clamp(0.0, size.height).toDouble();
      canvas.drawLine(Offset(0.5, y), Offset(0.5, end), paint);
      y += dash + gap;
    }
  }

  @override
  bool shouldRepaint(covariant _VerticalDashedPainter oldDelegate) =>
      oldDelegate.color != color;
}

/// 开关行便捷封装。
class TdSwitchRow extends StatelessWidget {
  final String label;
  final String? description;
  final bool value;
  final ValueChanged<bool>? onChanged;
  final bool enabled;

  const TdSwitchRow({
    Key? key,
    required this.label,
    this.description,
    required this.value,
    this.onChanged,
    this.enabled = true,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final p = TdPalette.of(context);
    return SettingRow(
      label: label,
      description: description,
      enabled: enabled,
      onTap: enabled && onChanged != null ? () => onChanged!(!value) : null,
      control: IgnorePointer(
        child: Switch(
          value: value,
          onChanged: enabled ? onChanged : null,
          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
          thumbColor: WidgetStateProperty.resolveWith(
            (s) => enabled ? Colors.white : p.disabled,
          ),
          trackColor: WidgetStateProperty.resolveWith(
            (s) => s.contains(WidgetState.selected)
                ? (enabled ? p.primary : p.primary.withOpacity(0.5))
                : p.subtle,
          ),
          trackOutlineColor: WidgetStateProperty.resolveWith(
            (s) => s.contains(WidgetState.selected)
                ? (enabled ? p.primary : p.primary.withOpacity(0.5))
                : p.line,
          ),
          overlayColor: WidgetStateProperty.all(Colors.transparent),
        ),
      ),
    );
  }
}

enum TdButtonVariant { primary, secondary, ghost, danger, dangerOutline }

/// 按钮。统一高度 40（幽灵态 36）。
class TdButton extends StatelessWidget {
  final String label;
  final IconData? icon;
  final TdButtonVariant variant;
  final VoidCallback? onPressed;
  final bool expand;
  final double? height;

  const TdButton({
    Key? key,
    required this.label,
    this.icon,
    this.variant = TdButtonVariant.primary,
    this.onPressed,
    this.expand = false,
    this.height,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final p = TdPalette.of(context);
    final h = height ??
        (variant == TdButtonVariant.ghost ? 36.0 : TdSpace.controlH);

    late Color bg, fg, border, hoverBg, pressedBg;
    switch (variant) {
      case TdButtonVariant.primary:
        bg = p.accent;
        fg = p.onAccent;
        border = Colors.transparent;
        hoverBg = p.primaryHover;
        pressedBg = p.primaryPressed;
        break;
      case TdButtonVariant.secondary:
        bg = p.surface;
        fg = p.text;
        border = p.line;
        hoverBg = p.hover;
        pressedBg = p.subtle;
        break;
      case TdButtonVariant.ghost:
        bg = Colors.transparent;
        fg = p.text2;
        border = Colors.transparent;
        hoverBg = p.hover;
        pressedBg = p.accentSoft;
        break;
      case TdButtonVariant.danger:
        bg = p.danger;
        fg = Colors.white;
        border = Colors.transparent;
        hoverBg = Color.lerp(p.danger, Colors.black, 0.12)!;
        pressedBg = Color.lerp(p.danger, Colors.black, 0.22)!;
        break;
      case TdButtonVariant.dangerOutline:
        bg = p.surface;
        fg = p.danger;
        border = p.danger.withOpacity(0.4);
        hoverBg = p.dangerBg;
        pressedBg = Color.lerp(p.surface, p.danger, 0.10)!;
        break;
    }

    final disabled = onPressed == null;
    final content = Row(
      mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        if (icon != null) ...[
          Icon(icon, size: 17, color: disabled ? p.disabled : fg),
          const SizedBox(width: 7),
        ],
        Text(label,
            style: TdFont.button.copyWith(
                color: disabled ? p.disabled : fg)),
      ],
    );

    final radius = BorderRadius.circular(TdSpace.btnRadius);
    final btn = Material(
      color: disabled
          ? (variant == TdButtonVariant.primary ? p.subtle : bg)
          : bg,
      borderRadius: radius,
      child: InkWell(
            focusColor: Colors.transparent,
        borderRadius: radius,
        onTap: onPressed,
        splashFactory: NoSplash.splashFactory,
        highlightColor: Colors.transparent,
        hoverColor: Colors.transparent,
        mouseCursor:
            disabled ? SystemMouseCursors.basic : SystemMouseCursors.click,
        // 无涟漪：hover / pressed 只替换底色（主按钮压暗，不叠白色蒙层）。
        overlayColor: WidgetStateProperty.resolveWith<Color?>((states) {
          if (disabled) return Colors.transparent;
          if (states.contains(WidgetState.pressed)) {
            return pressedBg;
          }
          if (states.contains(WidgetState.hovered) ||
              states.contains(WidgetState.focused)) {
            return hoverBg;
          }
          return Colors.transparent;
        }),
        child: AnimatedContainer(
          duration: TdSpace.motion,
          curve: Curves.easeOutCubic,
          height: h,
          padding: EdgeInsets.symmetric(horizontal: expand ? 0 : 18),
          decoration: BoxDecoration(
            borderRadius: radius,
            border: border == Colors.transparent
                ? null
                : Border.all(color: disabled ? p.line : border),
          ),
          alignment: Alignment.center,
          child: content,
        ),
      ),
    );

    return expand ? SizedBox(width: double.infinity, child: btn) : btn;
  }
}

/// 空状态。
class TdEmptyState extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? hint;
  final Widget? action;

  const TdEmptyState({
    Key? key,
    required this.icon,
    required this.title,
    this.hint,
    this.action,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final p = TdPalette.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 64,
              height: 64,
              decoration: BoxDecoration(
                color: p.subtle,
                shape: BoxShape.circle,
              ),
              alignment: Alignment.center,
              child: Icon(icon, size: 28, color: p.muted),
            ),
            const SizedBox(height: 14),
            Text(title,
                textAlign: TextAlign.center,
                style: TdFont.label.copyWith(
                    color: p.text, fontWeight: FontWeight.w600)),
            if (hint != null) ...[
              const SizedBox(height: 6),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 320),
                child: Text(hint!,
                    textAlign: TextAlign.center,
                    style: TdFont.desc.copyWith(color: p.text2)),
              ),
            ],
            if (action != null) ...[
              const SizedBox(height: 16),
              action!,
            ],
          ],
        ),
      ),
    );
  }
}

/// 提示条。用于"服务未运行""中继不可达""未安装"这类横幅。
class InfoBanner extends StatelessWidget {
  final String text;
  final int tone; // 复用 TdTone
  final IconData? icon;
  final Widget? action;

  const InfoBanner({
    Key? key,
    required this.text,
    this.tone = TdTone.neutral,
    this.icon,
    this.action,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final p = TdPalette.of(context);
    Color bg, fg, border;
    switch (tone) {
      case TdTone.danger:
        bg = p.dangerBg;
        fg = p.danger;
        border = p.danger.withOpacity(0.22);
        break;
      case TdTone.busy:
        bg = p.warnBg;
        fg = p.warnText;
        border = p.warn.withOpacity(0.25);
        break;
      case TdTone.online:
        bg = p.successBg;
        fg = p.successText;
        border = p.success.withOpacity(0.25);
        break;
      default:
        bg = p.subtle;
        fg = p.text2;
        border = p.line;
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: border),
      ),
      child: Row(
        children: [
          if (icon != null) ...[
            Icon(icon, size: 15, color: fg),
            const SizedBox(width: 9),
          ],
          Expanded(
            child: Text(text,
                style: TdFont.desc.copyWith(color: fg)),
          ),
          if (action != null) ...[const SizedBox(width: 10), action!],
        ],
      ),
    );
  }
}

/// 二级 tab（下划线式）。
class TdTabs extends StatelessWidget {
  final List<String> tabs;
  final int selected;
  final ValueChanged<int> onSelect;

  const TdTabs({
    Key? key,
    required this.tabs,
    required this.selected,
    required this.onSelect,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final p = TdPalette.of(context);
    return Container(
      height: 40,
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: p.line)),
      ),
      child: Row(
        children: [
          for (var i = 0; i < tabs.length; i++)
            InkWell(
              focusColor: Colors.transparent,
              onTap: () => onSelect(i),
              splashFactory: NoSplash.splashFactory,
              highlightColor: Colors.transparent,
              hoverColor: p.hover,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                decoration: BoxDecoration(
                  border: Border(
                    bottom: BorderSide(
                      width: 2,
                      color: i == selected ? p.accent : Colors.transparent,
                    ),
                  ),
                ),
                alignment: Alignment.center,
                child: Text(
                  tabs[i],
                  style: TdFont.label.copyWith(
                    color: i == selected ? p.accentInk : p.muted,
                    fontWeight:
                        i == selected ? FontWeight.w600 : FontWeight.w500,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
