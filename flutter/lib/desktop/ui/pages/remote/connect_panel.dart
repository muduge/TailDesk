import 'package:flutter/material.dart';
import 'package:taildesk/common.dart';
import 'package:taildesk/common/formatter/id_formatter.dart';
import 'package:taildesk/common/taildesk_connect.dart';
import 'package:taildesk/common/taildesk_connect_target.dart';
import 'package:taildesk/common/widgets/autocomplete.dart';
import 'package:taildesk/desktop/ui/tokens.dart';
import 'package:taildesk/desktop/ui/widgets/common.dart';
import 'package:taildesk/desktop/ui/widgets/inputs.dart';
import 'package:taildesk/models/peer_model.dart';

/// 纸卡右栏（宽 280）连接面板：无自身边框/圆角/底色，融进纸卡。
///
/// 设备 ID 输入带自动补全，候选来自 [AllPeersLoader]（与旧首页连接框同一数据源）；
/// 连接动作直接走 [connectTailDeskInput] / [connect]，不新增任何 socket 逻辑。
class ConnectPanel extends StatefulWidget {
  /// Android 移动壳传入：在连接地址输入框右侧显示「扫一扫」按钮。
  /// 桌面端不传（null），布局保持原样。
  final Future<void> Function()? onScan;

  const ConnectPanel({Key? key, this.onScan}) : super(key: key);

  @override
  State<ConnectPanel> createState() => _ConnectPanelState();
}

class _ConnectPanelState extends State<ConnectPanel> {
  final _idController = IDTextEditingController();
  final _idFocusNode = FocusNode();
  final _codeController = TextEditingController();
  final AllPeersLoader _allPeersLoader = AllPeersLoader();
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _allPeersLoader.init(setState);
    _allPeersLoader.getAllPeers();
  }

  @override
  void dispose() {
    _allPeersLoader.clear();
    _idFocusNode.dispose();
    _idController.dispose();
    _codeController.dispose();
    super.dispose();
  }

  void _hint(String message) {
    showToast(message);
  }

  Future<void> _submit() async {
    if (_busy) return;
    final raw = _idController.text.trim();
    if (raw.isEmpty) {
      _hint('先填写连接地址或配对码');
      return;
    }
    final code = _codeController.text.trim();
    setState(() => _busy = true);
    try {
      if (isTailDeskApp()) {
        if (code.isEmpty) {
          await connectTailDeskInput(context, raw);
          return;
        }
        final parsed = parseTailDeskConnectInput(raw);
        if (!parsed.ok) {
          _hint(translate(parsed.error ?? kTailDeskInvalidInput));
          return;
        }
        await connectTailDeskTarget(
          context,
          TailDeskConnectTarget(
            id: parsed.id,
            alias: parsed.alias,
            password: code,
            kind: parsed.kind,
          ),
        );
        return;
      }
      final id = _idController.id;
      if (id.isEmpty) {
        _hint('先填写连接地址或配对码');
        return;
      }
      await connect(context, id, password: code.isEmpty ? null : code);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = TdPalette.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: p.accentSoft,
                borderRadius: BorderRadius.circular(9),
              ),
              alignment: Alignment.center,
              child: Icon(Icons.link, size: 18, color: p.accentInk),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('连接一台设备',
                      style: TdFont.panelTitle.copyWith(color: p.text)),
                  const SizedBox(height: 2),
                  Text('输入对方的 9 位短 ID，或粘贴 tc 地址 / 配对码',
                      style: TdFont.small.copyWith(color: p.muted)),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 20),
        _idField(context),
        const SizedBox(height: TdSpace.formGap),
        TdTextField(
          controller: _codeController,
          label: '验证码（可选）',
          hint: '对方屏幕上的一次性密码',
          obscure: true,
          onSubmitted: (_) => _submit(),
        ),
        const Spacer(),
        TdButton(
          label: '连接',
          expand: true,
          onPressed: _busy ? null : _submit,
        ),
        const SizedBox(height: 12),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.lock_outline, size: 12, color: p.muted),
            const SizedBox(width: 5),
            Text(
              'P2P 优先 · 中继自动兜底',
              style: TdFont.small.copyWith(color: p.muted),
            ),
          ],
        ),
      ],
    );
  }

  Widget _idField(BuildContext context) {
    final p = TdPalette.of(context);
    return RawAutocomplete<Peer>(
      textEditingController: _idController,
      focusNode: _idFocusNode,
      displayStringForOption: (peer) => formatID(peer.id),
      optionsBuilder: (value) {
        final query = value.text.replaceAll(' ', '').toLowerCase();
        if (query.isEmpty) return const Iterable<Peer>.empty();
        return _allPeersLoader.peers
            .where((peer) =>
                peer.id.toLowerCase().contains(query) ||
                peer.alias.toLowerCase().contains(query) ||
                peer.hostname.toLowerCase().contains(query) ||
                peer.username.toLowerCase().contains(query))
            .take(6);
      },
      onSelected: (peer) {
        _idController.text = formatID(peer.id);
        _idFocusNode.unfocus();
      },
      fieldViewBuilder: (context, controller, focusNode, onFieldSubmitted) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('连接地址 / 短 ID',
                style: TdFont.desc.copyWith(
                    color: p.text2, fontWeight: FontWeight.w500)),
            const SizedBox(height: 6),
            _ConnectAddressField(
              controller: controller,
              focusNode: focusNode,
              onSubmitted: (_) => _submit(),
              onScan: widget.onScan == null
                  ? null
                  : () {
                      _idFocusNode.unfocus();
                      widget.onScan!();
                    },
            ),
          ],
        );
      },
      optionsViewBuilder: (context, onSelected, options) {
        final matches = options.toList(growable: false);
        if (matches.isEmpty) return const SizedBox.shrink();
        return Align(
          alignment: Alignment.topLeft,
          child: Container(
            decoration: BoxDecoration(
              color: p.surface,
              borderRadius: BorderRadius.circular(TdSpace.chipRadius),
              border: Border.all(color: p.line),
              boxShadow: const [
                BoxShadow(
                  color: Color(0x140F172A),
                  blurRadius: 12,
                  offset: Offset(0, 4),
                ),
              ],
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(TdSpace.chipRadius),
              child: Material(
                color: p.surface,
                elevation: 0,
                child: ConstrainedBox(
                  constraints:
                      const BoxConstraints(maxHeight: 200, maxWidth: 312),
                  child: ListView(
                    padding: EdgeInsets.zero,
                    shrinkWrap: true,
                    children: [
                      for (final peer in matches)
                        AutocompletePeerTile(
                          peer: peer,
                          onSelect: () => onSelected(peer),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 连接地址输入框：与 TdTextField 同一套外观（白底、hairline、10 圆角、高 42、
/// 聚焦 1.5px 金边 + 14% 金环、hover 边框加深）。
/// 单独写是因为它必须接 RawAutocomplete 的 controller / focusNode；
/// 之前这里只套了 InputDecoration，没跟着固定高度/自绘边框，
/// 结果只有约 21 逻辑 px 高、文字贴边、聚焦也没有光环。
class _ConnectAddressField extends StatefulWidget {
  final TextEditingController controller;
  final FocusNode focusNode;
  final ValueChanged<String>? onSubmitted;
  final VoidCallback? onScan;

  const _ConnectAddressField({
    Key? key,
    required this.controller,
    required this.focusNode,
    this.onSubmitted,
    this.onScan,
  }) : super(key: key);

  @override
  State<_ConnectAddressField> createState() => _ConnectAddressFieldState();
}

class _ConnectAddressFieldState extends State<_ConnectAddressField> {
  bool _hovered = false;

  @override
  void initState() {
    super.initState();
    widget.focusNode.addListener(_onFocusChange);
  }

  @override
  void didUpdateWidget(covariant _ConnectAddressField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.focusNode != widget.focusNode) {
      oldWidget.focusNode.removeListener(_onFocusChange);
      widget.focusNode.addListener(_onFocusChange);
    }
  }

  @override
  void dispose() {
    widget.focusNode.removeListener(_onFocusChange);
    super.dispose();
  }

  void _onFocusChange() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final p = TdPalette.of(context);
    final focused = widget.focusNode.hasFocus;
    final borderColor = focused
        ? p.primary
        : (_hovered ? p.muted.withOpacity(0.45) : p.lineStrong);
    return SizedBox(
      height: TdSpace.fieldH,
      child: MouseRegion(
        cursor: SystemMouseCursors.text,
        onEnter: (_) {
          if (!_hovered) setState(() => _hovered = true);
        },
        onExit: (_) {
          if (_hovered) setState(() => _hovered = false);
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () {
            if (!widget.focusNode.hasFocus) widget.focusNode.requestFocus();
          },
          child: AnimatedContainer(
            duration: TdSpace.motion,
            curve: Curves.easeOutCubic,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            decoration: BoxDecoration(
              color: p.surface,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: borderColor, width: focused ? 1.5 : 1),
              boxShadow: focused
                  ? [
                      BoxShadow(
                        color: p.primary.withOpacity(0.14),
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
                    focusNode: widget.focusNode,
                    autocorrect: false,
                    enableSuggestions: false,
                    maxLines: 1,
                    style: TdFont.body.copyWith(color: p.text),
                    cursorColor: p.primary,
                    cursorWidth: 1.6,
                    inputFormatters: [IDTextInputFormatter()],
                    onSubmitted: widget.onSubmitted,
                    decoration: InputDecoration(
                      hintText: '9 位短 ID、tc… 地址、TAILDESK: 配对码或 IP',
                      hintStyle: TdFont.body.copyWith(color: p.muted),
                      isDense: true,
                      isCollapsed: true,
                      filled: false,
                      hoverColor: Colors.transparent,
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                      disabledBorder: InputBorder.none,
                      contentPadding: EdgeInsets.zero,
                    ),
                  ),
                ),
                if (widget.onScan != null) ...[
                  const SizedBox(width: 6),
                  IconButton(
                    key: const ValueKey('taildesk-connect-scan'),
                    tooltip: '扫一扫',
                    onPressed: widget.onScan,
                    visualDensity: VisualDensity.compact,
                    constraints:
                        const BoxConstraints.tightFor(width: 34, height: 34),
                    padding: EdgeInsets.zero,
                    icon: Icon(Icons.qr_code_scanner_rounded,
                        size: 20, color: p.accentInk),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
