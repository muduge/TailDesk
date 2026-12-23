import 'package:flutter/material.dart';

/// 远程会话窗口（已连接态）的深色视觉令牌。
///
/// 会话窗口固定深色主题，不跟随系统；配色与 `tools/design/session-v6.html`
/// 一一对应：底 #141210、毛玻璃 rgba(24,21,18,.96)、金 #EFB348、
/// 文字白 .92/.62、分隔线白 .08、危险 #FF5C5C、成功 #3ECF8E。
class SessionColors {
  SessionColors._();

  /// 会话画面底色（设计稿 body/win 的 #141210）。
  static const Color canvas = Color(0xFF141210);

  /// 顶栏底色（rgba(22,19,16,.94)）。
  static const Color bar = Color(0xF0161310);

  /// 浮层面板底色（rgba(26,23,20,.98)）。
  static const Color panel = Color(0xFA1A1714);

  /// 控制中心列表底色（rgba(24,21,18,.96)）。
  static const Color surface = Color(0xF5181512);

  /// 金色强调（#EFB348）。
  static const Color accent = Color(0xFFEFB348);

  /// 金色淡底（rgba(239,179,72,.14)）。
  static const Color accentSoft = Color(0x24EFB348);

  /// 金色重底（hover / 选中，rgba(239,179,72,.28)）。
  static const Color accentStrong = Color(0x47EFB348);

  /// 主文字（白 .92）。
  static const Color text = Color(0xEBFFFFFF);

  /// 次文字（白 .62）。
  static const Color textMuted = Color(0x9EFFFFFF);

  /// 弱文字（白 .36，分组标题）。
  static const Color textFaint = Color(0x5CFFFFFF);

  /// 分隔线（白 .08）。
  static const Color divider = Color(0x14FFFFFF);

  /// 控件底色（白 .10）。
  static const Color control = Color(0x1AFFFFFF);

  /// hover 底色（白 .08）。
  static const Color hover = Color(0x14FFFFFF);

  /// 危险色（#FF5C5C）。
  static const Color danger = Color(0xFFFF5C5C);

  /// 成功色（#3ECF8E）。
  static const Color success = Color(0xFF3ECF8E);

  /// 琥珀告警（#F0A93B）。
  static const Color warn = Color(0xFFF0A93B);
}

/// 会话顶栏高度：36px（设计稿 `.bar`）。
const double kSessionTopBarHeight = 36.0;

/// 桌面端顶栏按钮尺寸（26px，设计稿 `.btn`）。
const double kSessionBarButtonSize = 26.0;

/// 桌面端控制中心尺寸（设计稿 `.panel` 352×398，留一点余量）。
const double kSessionPanelWidth = 352.0;
const double kSessionPanelMaxHeight = 420.0;
const double kSessionPanelNavWidth = 96.0;

/// 会话 UI 的等宽字体（计时 / 延迟 / 快捷键）。
const List<String> kSessionMonoFallback = <String>[
  'Consolas',
  'Menlo',
  'DejaVu Sans Mono',
  'monospace',
];

TextStyle sessionMono(double size, {Color? color}) => TextStyle(
      fontFamily: kSessionMonoFallback.first,
      fontFamilyFallback: kSessionMonoFallback,
      fontSize: size,
      color: color ?? SessionColors.text,
      height: 1.2,
    );

/// 控制中心分组标题（设计稿 `.gh`：10px、字距 .07em、白 .36）。
class SessionSectionHeader extends StatelessWidget {
  final String text;
  final EdgeInsets padding;

  const SessionSectionHeader(
    this.text, {
    Key? key,
    this.padding = const EdgeInsets.fromLTRB(12, 10, 12, 4),
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: padding,
      child: Text(
        text.toUpperCase(),
        style: const TextStyle(
          fontSize: 10,
          letterSpacing: 0.8,
          color: SessionColors.textFaint,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

/// 1px 分隔线（白 .08）。
class SessionDivider extends StatelessWidget {
  final double indent;
  const SessionDivider({Key? key, this.indent = 12}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 1,
      margin: EdgeInsets.symmetric(horizontal: indent),
      color: SessionColors.divider,
    );
  }
}

/// 控制中心里的一行：高 32（桌面）/ 44（触控），hover 白 .06。
class SessionRow extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final double height;
  final EdgeInsets padding;
  final Color? background;

  const SessionRow({
    Key? key,
    required this.child,
    this.onTap,
    this.height = 32,
    this.padding = const EdgeInsets.symmetric(horizontal: 12),
    this.background,
  }) : super(key: key);

  @override
  State<SessionRow> createState() => _SessionRowState();
}

class _SessionRowState extends State<SessionRow> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null;
    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) {
        if (enabled && !_hover) setState(() => _hover = true);
      },
      onExit: (_) {
        if (_hover) setState(() => _hover = false);
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Container(
          height: widget.height,
          padding: widget.padding,
          decoration: BoxDecoration(
            color: widget.background ??
                (_hover && enabled ? SessionColors.hover : Colors.transparent),
            borderRadius: BorderRadius.circular(6),
          ),
          child: widget.child,
        ),
      ),
    );
  }
}

/// 金色开关（设计稿 `.sw` 30×17，关：白 .14，开：金）。
class SessionSwitch extends StatelessWidget {
  final bool value;
  final ValueChanged<bool>? onChanged;

  const SessionSwitch({Key? key, required this.value, this.onChanged})
      : super(key: key);

  @override
  Widget build(BuildContext context) {
    final enabled = onChanged != null;
    return GestureDetector(
      onTap: enabled ? () => onChanged!(!value) : null,
      child: MouseRegion(
        cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          width: 30,
          height: 17,
          decoration: BoxDecoration(
            color: value
                ? (enabled ? SessionColors.accent : SessionColors.accentSoft)
                : SessionColors.control,
            borderRadius: BorderRadius.circular(9),
          ),
          child: AnimatedAlign(
            duration: const Duration(milliseconds: 140),
            curve: Curves.easeOut,
            alignment: value ? Alignment.centerRight : Alignment.centerLeft,
            child: Container(
              width: 13,
              height: 13,
              margin: const EdgeInsets.symmetric(horizontal: 2),
              decoration: BoxDecoration(
                color: enabled ? Colors.white : const Color(0x99FFFFFF),
                borderRadius: BorderRadius.circular(7),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 开关行：左标签、右开关。
///
/// 本地先乐观翻转，等控制中心重新拉取会话选项后再对齐（避免点了没反应）。
class SessionSwitchRow extends StatefulWidget {
  final String label;
  final bool value;
  final ValueChanged<bool>? onChanged;
  final double height;
  final String? trailing;

  const SessionSwitchRow({
    Key? key,
    required this.label,
    required this.value,
    this.onChanged,
    this.height = 32,
    this.trailing,
  }) : super(key: key);

  @override
  State<SessionSwitchRow> createState() => _SessionSwitchRowState();
}

class _SessionSwitchRowState extends State<SessionSwitchRow> {
  late bool _value = widget.value;

  @override
  void didUpdateWidget(covariant SessionSwitchRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.value != widget.value) _value = widget.value;
  }

  @override
  Widget build(BuildContext context) {
    return SessionRow(
      height: widget.height,
      onTap: widget.onChanged == null
          ? null
          : () {
              // 用本地 _value 取反，而不是旧 props 的 widget.value：
              // 快速连点时两次会拿到同一个旧值，导致第二次操作被吞。
              final next = !_value;
              setState(() => _value = next);
              widget.onChanged!(next);
            },
      child: Row(
        children: [
          Expanded(
            child: Text(
              widget.label,
              style: TextStyle(
                fontSize: 11.5,
                color: widget.onChanged == null
                    ? SessionColors.textFaint
                    : SessionColors.text,
              ),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (widget.trailing != null) ...[
            Text(widget.trailing!,
                style: sessionMono(10, color: SessionColors.textFaint)),
            const SizedBox(width: 8),
          ],
          SessionSwitch(
            value: _value,
            onChanged: widget.onChanged == null
                ? null
                : (v) {
                    setState(() => _value = v);
                    widget.onChanged!(v);
                  },
          ),
        ],
      ),
    );
  }
}

/// 单选行：13px 圆圈 + 标签 + 右侧英文/快捷键提示。
class SessionRadioRow extends StatefulWidget {
  final String label;
  final bool selected;
  final VoidCallback? onTap;
  final double height;
  final String? trailing;

  const SessionRadioRow({
    Key? key,
    required this.label,
    required this.selected,
    this.onTap,
    this.height = 32,
    this.trailing,
  }) : super(key: key);

  @override
  State<SessionRadioRow> createState() => _SessionRadioRowState();
}

class _SessionRadioRowState extends State<SessionRadioRow> {
  late bool _selected = widget.selected;

  @override
  void didUpdateWidget(covariant SessionRadioRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selected != widget.selected) _selected = widget.selected;
  }

  @override
  Widget build(BuildContext context) {
    return SessionRow(
      height: widget.height,
      onTap: widget.onTap == null
          ? null
          : () {
              setState(() => _selected = true);
              widget.onTap!();
            },
      child: Row(
        children: [
          Container(
            width: 13,
            height: 13,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(
                color: _selected
                    ? SessionColors.accent
                    : const Color(0x42FFFFFF),
                width: 1.5,
              ),
            ),
            child: _selected
                ? Center(
                    child: Container(
                      width: 5,
                      height: 5,
                      decoration: const BoxDecoration(
                        color: SessionColors.accent,
                        shape: BoxShape.circle,
                      ),
                    ),
                  )
                : null,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              widget.label,
              style: TextStyle(
                fontSize: 11.5,
                color: widget.onTap == null
                    ? SessionColors.textFaint
                    : (_selected ? SessionColors.accent : SessionColors.text),
                fontWeight: _selected ? FontWeight.w600 : FontWeight.w400,
              ),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (widget.trailing != null)
            Text(widget.trailing!,
                style: sessionMono(10, color: SessionColors.textFaint)),
        ],
      ),
    );
  }
}

/// 动作行：标签 + 可选右侧值 + 可选图标；[danger] 时文字用红色。
class SessionActionRow extends StatelessWidget {
  final String label;
  final IconData? icon;
  final VoidCallback? onTap;
  final double height;
  final String? trailing;
  final bool danger;
  final bool active;

  const SessionActionRow({
    Key? key,
    required this.label,
    this.icon,
    this.onTap,
    this.height = 32,
    this.trailing,
    this.danger = false,
    this.active = false,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final color = danger
        ? SessionColors.danger
        : (active ? SessionColors.accent : SessionColors.text);
    return SessionRow(
      height: height,
      onTap: onTap,
      child: Row(
        children: [
          if (icon != null) ...[
            Icon(icon, size: 14, color: onTap == null ? SessionColors.textFaint : color),
            const SizedBox(width: 8),
          ],
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                fontSize: 11.5,
                color: onTap == null ? SessionColors.textFaint : color,
                fontWeight: danger ? FontWeight.w600 : FontWeight.w400,
              ),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (trailing != null)
            Text(trailing!,
                style: sessionMono(10, color: SessionColors.textFaint)),
        ],
      ),
    );
  }
}

/// 只读统计行（连接质量）：左标签、右等宽数值。
class SessionStatRow extends StatelessWidget {
  final String label;
  final String value;
  final double height;

  const SessionStatRow({
    Key? key,
    required this.label,
    required this.value,
    this.height = 30,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return Container(
      height: height,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Row(
        children: [
          Expanded(
            child: Text(label,
                style: const TextStyle(
                    fontSize: 11.5, color: SessionColors.textMuted)),
          ),
          Text(value,
              style: sessionMono(11, color: SessionColors.text),
              overflow: TextOverflow.ellipsis),
        ],
      ),
    );
  }
}

/// 分段选择（设计稿 `.seg`）：小胶囊，选中金色。
class SessionSegmented<T> extends StatefulWidget {
  final List<(T, String)> options;
  final T? value;
  final ValueChanged<T>? onChanged;
  final double fontSize;

  const SessionSegmented({
    Key? key,
    required this.options,
    required this.value,
    this.onChanged,
    this.fontSize = 9.5,
  }) : super(key: key);

  @override
  State<SessionSegmented<T>> createState() => _SessionSegmentedState<T>();
}

class _SessionSegmentedState<T> extends State<SessionSegmented<T>> {
  late T? _value = widget.value;

  @override
  void didUpdateWidget(covariant SessionSegmented<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.value != widget.value) _value = widget.value;
  }

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 3,
      runSpacing: 3,
      alignment: WrapAlignment.end,
      children: widget.options.map((e) {
        final selected = e.$1 == _value;
        final enabled = widget.onChanged != null;
        return GestureDetector(
          onTap: enabled
              ? () {
                  setState(() => _value = e.$1);
                  widget.onChanged!(e.$1);
                }
              : null,
          child: MouseRegion(
            cursor:
                enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: selected
                    ? SessionColors.accentStrong
                    : SessionColors.control,
                borderRadius: BorderRadius.circular(4),
              ),
              child: Text(
                e.$2,
                style: TextStyle(
                  fontSize: widget.fontSize,
                  color: selected
                      ? SessionColors.accent
                      : (enabled
                          ? SessionColors.textMuted
                          : SessionColors.textFaint),
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                ),
              ),
            ),
          ),
        );
      }).toList(),
    );
  }
}

/// 滑块行：标签 + 3px 轨道 + 10px 白点 + 数值。
class SessionSliderRow extends StatefulWidget {
  final String label;
  final double value;
  final double min;
  final double max;
  final ValueChanged<double>? onChanged;
  final String Function(double)? valueText;
  final double height;
  final bool integer;

  const SessionSliderRow({
    Key? key,
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    this.onChanged,
    this.valueText,
    this.height = 32,
    this.integer = true,
  }) : super(key: key);

  @override
  State<SessionSliderRow> createState() => _SessionSliderRowState();
}

class _SessionSliderRowState extends State<SessionSliderRow> {
  late double _value = widget.value;

  @override
  void didUpdateWidget(covariant SessionSliderRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.value != widget.value) _value = widget.value;
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onChanged != null;
    final v = _value.clamp(widget.min, widget.max).toDouble();
    final text = widget.valueText != null
        ? widget.valueText!(v)
        : (widget.integer ? v.round().toString() : v.toStringAsFixed(1));
    return Container(
      height: widget.height,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Row(
        children: [
          Expanded(
            child: Text(widget.label,
                style: TextStyle(
                  fontSize: 11.5,
                  color: enabled ? SessionColors.text : SessionColors.textFaint,
                ),
                overflow: TextOverflow.ellipsis),
          ),
          SizedBox(
            width: 92,
            height: 20,
            child: _SessionSliderTrack(
              value: v,
              min: widget.min,
              max: widget.max,
              enabled: enabled,
              onChanged: enabled
                  ? (nv) {
                      setState(() => _value = nv);
                      widget.onChanged!(nv);
                    }
                  : null,
            ),
          ),
          const SizedBox(width: 8),
          SizedBox(
            width: 38,
            child: Text(text,
                textAlign: TextAlign.right,
                style: sessionMono(10,
                    color: enabled
                        ? SessionColors.textMuted
                        : SessionColors.textFaint)),
          ),
        ],
      ),
    );
  }
}

class _SessionSliderTrack extends StatelessWidget {
  final double value;
  final double min;
  final double max;
  final bool enabled;
  final ValueChanged<double>? onChanged;

  const _SessionSliderTrack({
    Key? key,
    required this.value,
    required this.min,
    required this.max,
    required this.enabled,
    this.onChanged,
  }) : super(key: key);

  void _emit(BuildContext context, double dx, double width) {
    if (onChanged == null || width <= 0) return;
    final ratio = (dx / width).clamp(0.0, 1.0);
    onChanged!(min + (max - min) * ratio);
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
      final width = constraints.maxWidth;
      final ratio = max > min ? ((value - min) / (max - min)).clamp(0.0, 1.0) : 0.0;
      final knobX = (width - 10) * ratio;
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: enabled
            ? (d) => _emit(context, d.localPosition.dx, width)
            : null,
        onHorizontalDragUpdate: enabled
            ? (d) => _emit(context, d.localPosition.dx, width)
            : null,
        child: MouseRegion(
          cursor:
              enabled ? SystemMouseCursors.resizeLeftRight : SystemMouseCursors.basic,
          child: Stack(
            alignment: Alignment.centerLeft,
            children: [
              Container(
                height: 3,
                decoration: BoxDecoration(
                  color: SessionColors.control,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              FractionallySizedBox(
                widthFactor: ratio,
                child: Container(
                  height: 3,
                  decoration: BoxDecoration(
                    color: enabled
                        ? SessionColors.accent
                        : SessionColors.accentSoft,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              Positioned(
                left: knobX,
                child: Container(
                  width: 10,
                  height: 10,
                  decoration: const BoxDecoration(
                    color: Colors.white,
                    shape: BoxShape.circle,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    });
  }
}

/// 顶栏上的小图标按钮（26×26，圆角 7）。
class SessionBarIconButton extends StatefulWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;
  final bool active;
  final double size;
  final Color? iconColor;

  const SessionBarIconButton({
    Key? key,
    required this.icon,
    required this.tooltip,
    this.onTap,
    this.active = false,
    this.size = kSessionBarButtonSize,
    this.iconColor,
  }) : super(key: key);

  @override
  State<SessionBarIconButton> createState() => _SessionBarIconButtonState();
}

class _SessionBarIconButtonState extends State<SessionBarIconButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final color = widget.onTap == null
        ? SessionColors.textFaint
        : (widget.active
            ? SessionColors.accent
            : (widget.iconColor ??
                (_hover ? Colors.white : SessionColors.textMuted)));
    return Tooltip(
      message: widget.tooltip,
      waitDuration: const Duration(milliseconds: 500),
      child: MouseRegion(
        cursor: widget.onTap == null
            ? SystemMouseCursors.basic
            : SystemMouseCursors.click,
        onEnter: (_) {
          if (widget.onTap != null) setState(() => _hover = true);
        },
        onExit: (_) {
          if (_hover) setState(() => _hover = false);
        },
        child: GestureDetector(
          onTap: widget.onTap,
          child: Container(
            width: widget.size,
            height: widget.size,
            decoration: BoxDecoration(
              color: _hover && widget.onTap != null
                  ? SessionColors.hover
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(7),
            ),
            child: Icon(widget.icon, size: widget.size * 0.54, color: color),
          ),
        ),
      ),
    );
  }
}

/// 信号格：3 格，按延迟上色（<30 绿 / 30–80 琥珀 / >80 红）。
class SessionSignalBars extends StatelessWidget {
  final int? delayMs;
  const SessionSignalBars({Key? key, this.delayMs}) : super(key: key);

  Color get _color {
    final d = delayMs;
    if (d == null) return SessionColors.textFaint;
    if (d < 30) return SessionColors.success;
    if (d <= 80) return SessionColors.warn;
    return SessionColors.danger;
  }

  @override
  Widget build(BuildContext context) {
    const heights = [4.0, 7.0, 10.0];
    // 延迟越高，点亮的格数越少（>80 只留 1 格）。
    final d = delayMs;
    final lit = d == null
        ? 0
        : d < 30
            ? 3
            : (d <= 80 ? 2 : 1);
    return SizedBox(
      width: 13,
      height: 11,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          for (var i = 0; i < 3; i++) ...[
            if (i > 0) const SizedBox(width: 2),
            Container(
              width: 3,
              height: heights[i],
              decoration: BoxDecoration(
                color: i < lit ? _color : SessionColors.control,
                borderRadius: BorderRadius.circular(1),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
