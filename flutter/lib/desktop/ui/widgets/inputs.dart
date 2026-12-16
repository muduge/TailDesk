import 'package:flutter/material.dart';

import '../pages/remote/device_selection.dart';
import '../tokens.dart';
import 'common.dart';

/// 分段控件。用于 2-4 个互斥选项（主题、访问模式、画质预设）。
class TdSegmented<T> extends StatelessWidget {
  final List<(T, String)> options;
  final T value;
  final ValueChanged<T>? onChanged;
  final bool enabled;

  /// 撑满父级宽度，每段等分（登录/注册这类左右对称的切换用）。
  final bool expand;

  const TdSegmented({
    Key? key,
    required this.options,
    required this.value,
    this.onChanged,
    this.enabled = true,
    this.expand = false,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final p = TdPalette.of(context);
    return Container(
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: p.line),
      ),
      child: Row(
        mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
        children: [
          for (final (v, label) in options)
            Builder(builder: (_) {
              final item = InkWell(
                focusColor: Colors.transparent,
                borderRadius: BorderRadius.circular(6),
                splashFactory: NoSplash.splashFactory,
                highlightColor: Colors.transparent,
                hoverColor: p.hover,
                onTap: enabled && onChanged != null
                    ? () => onChanged!(v)
                    : null,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 13, vertical: 7),
                  alignment: expand ? Alignment.center : null,
                  decoration: BoxDecoration(
                    color: v == value ? p.accentSoft : Colors.transparent,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(
                      color: v == value ? p.accentLine : Colors.transparent,
                    ),
                  ),
                  child: Text(
                    label,
                    style: TdFont.body.copyWith(
                      color: !enabled
                          ? p.disabled
                          : (v == value ? p.accentInk : p.text2),
                      fontWeight:
                          v == value ? FontWeight.w600 : FontWeight.w400,
                    ),
                  ),
                ),
              );
              return expand ? Expanded(child: item) : item;
            }),
        ],
      ),
    );
  }
}

/// 下拉。统一高度 40。
class TdDropdown<T> extends StatelessWidget {
  final List<(T, String)> items;
  final T value;
  final ValueChanged<T>? onChanged;
  final bool enabled;
  final double? width;

  const TdDropdown({
    Key? key,
    required this.items,
    required this.value,
    this.onChanged,
    this.enabled = true,
    this.width,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final p = TdPalette.of(context);
    return Container(
      width: width,
      height: TdSpace.fieldH,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: BoxDecoration(
        color: enabled ? p.surface : p.subtle,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: p.lineStrong),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<T>(
          value: value,
          isExpanded: width != null,
          isDense: true,
          icon: Icon(Icons.keyboard_arrow_down, size: 18, color: p.muted),
          borderRadius: BorderRadius.circular(TdSpace.chipRadius),
          dropdownColor: p.surface,
          focusColor: Colors.transparent,
          style: TdFont.body.copyWith(color: enabled ? p.text : p.disabled),
          items: [
            for (final (v, label) in items)
              DropdownMenuItem<T>(
                value: v,
                child: Text(label,
                    style: TdFont.body.copyWith(
                        color: enabled ? p.text : p.disabled)),
              ),
          ],
          onChanged: enabled && onChanged != null
              ? (v) {
                  if (v != null) onChanged!(v);
                }
              : null,
        ),
      ),
    );
  }
}

/// 输入框。统一高度 40，白底 hairline 描边、10 圆角；
/// 聚焦时 accent 1px 边 + 3px 18% accent 光环。
class TdTextField extends StatefulWidget {
  final TextEditingController controller;
  final String? hint;
  final String? label;
  final String? error;
  final bool obscure;
  final bool numeric;
  final TextInputType? keyboardType;
  final bool? autocorrect;
  final bool? enableSuggestions;
  final double? width;
  final Widget? suffix;
  final ValueChanged<String>? onSubmitted;
  final ValueChanged<String>? onChanged;

  const TdTextField({
    Key? key,
    required this.controller,
    this.hint,
    this.label,
    this.error,
    this.obscure = false,
    this.numeric = false,
    this.keyboardType,
    this.autocorrect,
    this.enableSuggestions,
    this.width,
    this.suffix,
    this.onSubmitted,
    this.onChanged,
  }) : super(key: key);

  @override
  State<TdTextField> createState() => _TdTextFieldState();
}

class _TdTextFieldState extends State<TdTextField> {
  final FocusNode _focus = FocusNode();
  bool _focused = false;
  bool _hovered = false;

  @override
  void initState() {
    super.initState();
    _focus.addListener(_onFocusChange);
  }

  void _onFocusChange() {
    if (!mounted || _focused == _focus.hasFocus) return;
    setState(() => _focused = _focus.hasFocus);
  }

  @override
  void dispose() {
    _focus.removeListener(_onFocusChange);
    _focus.dispose();
    super.dispose();
  }

  Color _borderColor(TdPalette p, bool error) {
    if (error) return p.danger;
    if (_focused) return p.primary;
    if (_hovered) return p.muted.withOpacity(0.45);
    return p.lineStrong;
  }

  @override
  Widget build(BuildContext context) {
    final p = TdPalette.of(context);
    final errorColor = widget.error != null;
    final focusColor = errorColor ? p.danger : p.primary;
    final field = SizedBox(
      width: widget.width,
      height: TdSpace.fieldH,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          if (!_focus.hasFocus) _focus.requestFocus();
        },
        child: MouseRegion(
          cursor: SystemMouseCursors.text,
          onEnter: (_) {
            if (!_hovered) setState(() => _hovered = true);
          },
          onExit: (_) {
            if (_hovered) setState(() => _hovered = false);
          },
          child: AnimatedContainer(
            duration: TdSpace.motion,
            curve: Curves.easeOutCubic,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            decoration: BoxDecoration(
              // 自己画底和边框：不受全局 InputDecorationTheme 的灰底影响，
              // 正常 / 悬停 / 聚焦 / 错误 四态都在这里统一控制。
              color: p.surface,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: _borderColor(p, errorColor),
                width: _focused ? 1.5 : 1,
              ),
              boxShadow: _focused
                  ? [
                      BoxShadow(
                        color: focusColor.withOpacity(0.14),
                        spreadRadius: 3,
                        blurRadius: 0,
                      ),
                    ]
                  : null,
            ),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: widget.controller,
                    focusNode: _focus,
                    obscureText: widget.obscure,
                    keyboardType: widget.keyboardType ??
                        (widget.numeric
                            ? TextInputType.number
                            : TextInputType.text),
                    autocorrect: widget.autocorrect ?? true,
                    enableSuggestions: widget.enableSuggestions ?? true,
                    style: TdFont.body.copyWith(
                      color: p.text,
                      fontFeatures: widget.numeric
                          ? const [FontFeature.tabularFigures()]
                          : null,
                    ),
                    cursorColor: p.primary,
                    cursorWidth: 1.6,
                    onSubmitted: widget.onSubmitted,
                    onChanged: widget.onChanged,
                    decoration: InputDecoration(
                      hintText: widget.hint,
                      hintStyle: TdFont.body.copyWith(color: p.muted),
                      isDense: true,
                      isCollapsed: true,
                      filled: false,
                      // 全局主题的 hoverColor 是 #E0E0E0：不关掉的话鼠标一进输入框，
                      // 里面就整块变灰（像浏览器自动填充）。输入框自己的状态交给上面的边框/光环。
                      hoverColor: Colors.transparent,
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                      disabledBorder: InputBorder.none,
                      errorBorder: InputBorder.none,
                      focusedErrorBorder: InputBorder.none,
                      contentPadding: EdgeInsets.zero,
                    ),
                  ),
                ),
                if (widget.suffix != null) ...[
                  const SizedBox(width: 6),
                  widget.suffix!,
                ],
              ],
            ),
          ),
        ),
      ),
    );

    if (widget.label == null && widget.error == null) return field;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (widget.label != null) ...[
          Text(widget.label!,
              style: TdFont.desc.copyWith(
                  color: p.text2, fontWeight: FontWeight.w500)),
          const SizedBox(height: 6),
        ],
        field,
        if (widget.error != null) ...[
          const SizedBox(height: 4),
          Text(widget.error!,
              style: TdFont.small.copyWith(color: p.danger)),
        ],
      ],
    );
  }
}

/// 搜索输入框。
///
/// 轻量样式：浅灰底、无重边框，聚焦后切白底并加一圈浅描边；左侧放大镜、
/// 输入后右侧出现清除按钮。按主流桌面应用（Apple HIG / Fluent）的搜索框
/// 约定：搜索图标 + 描述性占位符 + 清除按钮。
class TdSearchField extends StatefulWidget {
  final TextEditingController controller;
  final String hint;
  final ValueChanged<String>? onChanged;
  final double? width;
  final bool autofocus;

  const TdSearchField({
    Key? key,
    required this.controller,
    required this.hint,
    this.onChanged,
    this.width,
    this.autofocus = false,
  }) : super(key: key);

  @override
  State<TdSearchField> createState() => _TdSearchFieldState();
}

class _TdSearchFieldState extends State<TdSearchField> {
  late final FocusNode _focus = FocusNode();
  bool _focused = false;
  bool _hovered = false;

  @override
  void initState() {
    super.initState();
    _focus.addListener(_onFocusChange);
    widget.controller.addListener(_onTextChange);
  }

  @override
  void didUpdateWidget(covariant TdSearchField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onTextChange);
      widget.controller.addListener(_onTextChange);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onTextChange);
    _focus.removeListener(_onFocusChange);
    _focus.dispose();
    super.dispose();
  }

  void _onFocusChange() {
    if (!mounted || _focused == _focus.hasFocus) return;
    setState(() => _focused = _focus.hasFocus);
  }

  void _onTextChange() {
    if (mounted) setState(() {});
  }

  void _clear() {
    widget.controller.clear();
    widget.onChanged?.call('');
  }

  @override
  Widget build(BuildContext context) {
    final p = TdPalette.of(context);
    final hasText = widget.controller.text.isNotEmpty;
    return MouseRegion(
      onEnter: (_) {
        if (!_hovered) setState(() => _hovered = true);
      },
      onExit: (_) {
        if (_hovered) setState(() => _hovered = false);
      },
      child: SizedBox(
        width: widget.width,
        height: 38,
        child: AnimatedContainer(
          duration: TdSpace.motion,
          curve: Curves.easeOutCubic,
          decoration: BoxDecoration(
            color: p.surface,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
                color: _focused
                    ? p.primary
                    : (_hovered ? p.muted.withOpacity(0.45) : p.lineStrong)),
            boxShadow: _focused
                ? [
                    BoxShadow(
                      color: p.primary.withOpacity(0.14),
                      spreadRadius: 3,
                      blurRadius: 0,
                    ),
                  ]
                : null,
          ),
          padding: const EdgeInsets.only(left: 11, right: 6),
          child: Row(
            children: [
              Icon(Icons.search,
                  size: 16, color: _focused ? p.primary : p.muted),
              const SizedBox(width: 6),
              Expanded(
                child: TextField(
                  controller: widget.controller,
                  focusNode: _focus,
                  autofocus: widget.autofocus,
                  style: TdFont.body.copyWith(color: p.text),
                  cursorColor: p.primary,
                  cursorWidth: 1.6,
                  onChanged: widget.onChanged,
                  decoration: InputDecoration(
                    hintText: widget.hint,
                    hintStyle: TdFont.body.copyWith(color: p.muted),
                    isDense: true,
                    isCollapsed: true,
                    filled: false,
                    hoverColor: Colors.transparent,
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    contentPadding: EdgeInsets.zero,
                  ),
                ),
              ),
              if (hasText)
                InkWell(
                  focusColor: Colors.transparent,
                  borderRadius: BorderRadius.circular(8),
                  onTap: _clear,
                  splashFactory: NoSplash.splashFactory,
                  highlightColor: Colors.transparent,
                  hoverColor: p.hover,
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: Icon(Icons.cancel, size: 15, color: p.muted),
                  ),
                )
              else
                const SizedBox(width: 4),
            ],
          ),
        ),
      ),
    );
  }
}

/// 设备行。高 56，左侧状态点，中间名称 + ID，右侧标签和更多按钮。
class DeviceListItem extends StatelessWidget {
  final String name;
  final String id;
  final bool? online; // null = 不显示状态点
  final List<(String, int)> tags; // (文本, TdTone)
  final bool isSelf;
  final VoidCallback? onTap;
  final VoidCallback? onMore;

  /// 非空时用平台 Logo 代替左侧状态点（如 windows / android / macos / linux）：
  /// 在线 = 金色，离线 = 灰色。
  final String? platform;

  /// 是否在名称下面显示第二行 [id]。设备地址很长（tailcat 地址 300+ 字符），
  /// 有些列表只需要名称，可关掉这一行；完整地址仍可在设备详情页查看复制。
  final bool showId;

  const DeviceListItem({
    Key? key,
    required this.name,
    required this.id,
    this.online,
    this.tags = const [],
    this.isSelf = false,
    this.onTap,
    this.onMore,
    this.platform,
    this.showId = true,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final p = TdPalette.of(context);
    return Material(
      color: Colors.transparent,
      child: InkWell(
        focusColor: Colors.transparent,
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        splashFactory: NoSplash.splashFactory,
        highlightColor: Colors.transparent,
        hoverColor: p.hover,
        child: Container(
          height: TdSpace.deviceRowH,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            children: [
              if (platform != null) ...[
                PlatformMark(
                  platform: platform!,
                  size: 20,
                  color: (online ?? false) ? p.accentInk : p.muted,
                ),
                const SizedBox(width: 12),
              ] else if (online != null) ...[
                Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    color: online! ? p.success : p.offline,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 14),
              ],
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TdFont.label.copyWith(color: p.text)),
                    if (showId) ...[
                      const SizedBox(height: 2),
                      Text(id,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TdFont.idNum.copyWith(color: p.muted)),
                    ],
                  ],
                ),
              ),
              for (final (text, tone) in tags) ...[
                const SizedBox(width: 6),
                _miniTag(text, tone, p),
              ],
              if (onMore != null) ...[
                const SizedBox(width: 4),
                InkWell(
                  focusColor: Colors.transparent,
                  borderRadius: BorderRadius.circular(8),
                  splashFactory: NoSplash.splashFactory,
                  highlightColor: Colors.transparent,
                  hoverColor: p.hover,
                  onTap: onMore,
                  child: SizedBox(
                    width: 28,
                    height: 28,
                    child: Icon(Icons.more_horiz, size: 17, color: p.muted),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _miniTag(String text, int tone, TdPalette p) {
    late Color bg, fg, border;
    switch (tone) {
      case TdTone.online:
        bg = p.successBg;
        fg = p.successText;
        border = p.success.withOpacity(0.30);
        break;
      case TdTone.danger:
        bg = p.dangerBg;
        fg = p.danger;
        border = p.danger.withOpacity(0.30);
        break;
      case TdTone.busy:
        bg = p.warnBg;
        fg = p.warnText;
        border = p.warn.withOpacity(0.30);
        break;
      default:
        bg = p.subtle;
        fg = p.text2;
        border = p.line;
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(TdSpace.tagRadius),
        border: Border.all(color: border),
      ),
      child: Text(text, style: TdFont.small.copyWith(color: fg)),
    );
  }
}
