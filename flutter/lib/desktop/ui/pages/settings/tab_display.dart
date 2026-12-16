import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:taildesk/common.dart';
import 'package:taildesk/common/widgets/setting_widgets.dart';
import 'package:taildesk/consts.dart';
import 'package:taildesk/desktop/widgets/remote_toolbar.dart';
import 'package:taildesk/models/platform_model.dart';

import '../../tokens.dart';
import '../../widgets/common.dart';
import '../../widgets/inputs.dart';

const double _kContentWidth = 760.0;

/// 20 项会话默认值按功能分组（顺序与旧 `otherDefaultSettings()` 一致，
/// 分组只是视觉上的，条件显示仍由 otherDefaultSettings() 自己决定）。
const Map<String, List<String>> _kDefaultGroups = <String, List<String>>{
  '画面': [
    kOptionViewOnly,
    kOptionShowQualityMonitor,
    kOptionPrivacyMode,
    kOptionI444,
  ],
  '输入': [
    kOptionShowRemoteCursor,
    kOptionFollowRemoteCursor,
    kOptionFollowRemoteWindow,
    kOptionZoomCursor,
    kKeyReverseMouseWheel,
    kOptionSwapLeftRightMouse,
  ],
  '声音': [kOptionDisableAudio],
  '剪贴板': [kOptionEnableFileCopyPaste, kOptionDisableClipboard],
  '多屏': [
    kKeyShowDisplaysAsIndividualWindows,
    kKeyUseAllMyDisplaysForTheRemoteSession,
  ],
  '工具栏': [kKeyShowMonitorsToolbar, kOptionCollapseToolbar],
  '终端': [kOptionTerminalPersistent, kOptionAllowTerminalClipboardWrite],
  '安全': [kOptionLockAfterSessionEnd],
};

/// 内容列：最多 760 宽、水平居中，外面套一层 SingleChildScrollView。
Widget _body(List<Widget> cards) {
  return SingleChildScrollView(
    padding: const EdgeInsets.fromLTRB(
        TdSpace.page, 24, TdSpace.page, 24),
    child: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: _kContentWidth),
        child: _cards(cards),
      ),
    ),
  );
}

bool _isEmptySection(Widget w) =>
    w is SizedBox &&
    w.child == null &&
    w.width == 0.0 &&
    w.height == 0.0;

Widget _cards(List<Widget> cards) {
  final out = <Widget>[];
  for (final card in cards) {
    if (_isEmptySection(card)) continue;
    if (out.isNotEmpty) {
      out.add(const SizedBox(height: 16));
      out.add(const TdDivider());
      out.add(const SizedBox(height: 16));
    }
    out.add(card);
  }
  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    mainAxisSize: MainAxisSize.min,
    children: out,
  );
}

Widget _rows(List<Widget> rows) {
  final out = <Widget>[];
  for (var i = 0; i < rows.length; i++) {
    if (i > 0) out.add(const TdDivider());
    out.add(rows[i]);
  }
  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    mainAxisSize: MainAxisSize.min,
    children: out,
  );
}

/// 画面与体验：视图/滚动/画质/编码器/触控板/隐私/性能/工具栏
/// + 20 项会话默认值。
class DisplayTab extends StatefulWidget {
  const DisplayTab({Key? key}) : super(key: key);

  @override
  State<DisplayTab> createState() => _DisplayTabState();
}

class _DisplayTabState extends State<DisplayTab> {
  void _refresh() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return _body([
      _displayCard(),
      _hwcodecCard(),
      _renderCard(),
      _defaultsCard(),
    ]);
  }

  // ------------------------------------------- 显示 / 画质 / 编码 / 触控板

  Widget _displayCard() {
    final p = TdPalette.of(context);
    final viewStyle = bind.mainGetUserDefaultOption(key: kOptionViewStyle);
    final scrollStyle = bind.mainGetUserDefaultOption(key: kOptionScrollStyle);
    final quality = bind.mainGetUserDefaultOption(key: kOptionImageQuality);
    final privacyRow = _privacyImplRow();

    final children = <Widget>[
      _viewStyleRow(viewStyle),
      const TdDivider(),
      _scrollStyleRow(scrollStyle),
      if (!isWeb && scrollStyle == kRemoteScrollStyleEdge)
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 14),
          child: _goldSlider(
            context,
            EdgeThicknessControl(
              colorScheme: _tdColorScheme(context, p),
              value: double.tryParse(bind.mainGetUserDefaultOption(
                      key: kOptionEdgeScrollEdgeThickness)) ??
                  100.0,
              onChanged: isOptionFixed(kOptionEdgeScrollEdgeThickness)
                  ? null
                  : (value) async {
                      await bind.mainSetUserDefaultOption(
                          key: kOptionEdgeScrollEdgeThickness,
                          value: value.round().toString());
                      _refresh();
                    },
            ),
          ),
        ),
      const TdDivider(),
      _qualityRow(quality),
      if (quality == kRemoteImageQualityCustom)
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 14),
          child: _goldSlider(
            context,
            Theme(
              data: Theme.of(context).copyWith(
                colorScheme: _tdColorScheme(context, p),
              ),
              child: customImageQualitySetting(),
            ),
          ),
        ),
      const TdDivider(),
      _codecRow(),
      if (isDesktop) ...[
        const TdDivider(),
        _trackpadRow(),
      ],
      if (privacyRow != null) ...[
        const TdDivider(),
        privacyRow,
      ],
    ];

    return TdCard(
      title: translate('Display'),
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: children,
      ),
    );
  }

  Widget _viewStyleRow(String value) {
    return SettingRow(
      label: translate('Default View Style'),
      control: TdSegmented<String>(
        options: [
          (kRemoteViewStyleOriginal, translate('Scale original')),
          (kRemoteViewStyleAdaptive, translate('Scale adaptive')),
        ],
        value: value,
        enabled: !isOptionFixed(kOptionViewStyle),
        onChanged: (v) async {
          await bind.mainSetUserDefaultOption(key: kOptionViewStyle, value: v);
          _refresh();
        },
      ),
    );
  }

  Widget _scrollStyleRow(String value) {
    return SettingRow(
      label: translate('Default Scroll Style'),
      control: TdSegmented<String>(
        options: [
          (kRemoteScrollStyleAuto, translate('ScrollAuto')),
          (kRemoteScrollStyleBar, translate('Scrollbar')),
          if (!isWeb) (kRemoteScrollStyleEdge, translate('ScrollEdge')),
        ],
        value: value,
        enabled: !isOptionFixed(kOptionScrollStyle),
        onChanged: (v) async {
          await bind.mainSetUserDefaultOption(key: kOptionScrollStyle, value: v);
          _refresh();
        },
      ),
    );
  }

  Widget _qualityRow(String value) {
    return SettingRow(
      label: translate('Default Image Quality'),
      control: TdSegmented<String>(
        options: [
          (kRemoteImageQualityBest, translate('Good image quality')),
          (kRemoteImageQualityBalanced, translate('Balanced')),
          (kRemoteImageQualityLow, translate('Optimize reaction time')),
          (kRemoteImageQualityCustom, translate('Custom')),
        ],
        value: value,
        enabled: !isOptionFixed(kOptionImageQuality),
        onChanged: (v) async {
          await bind.mainSetUserDefaultOption(key: kOptionImageQuality, value: v);
          _refresh();
        },
      ),
    );
  }

  Widget _codecRow() {
    final keys = <String>['auto', 'vp8', 'vp9', 'av1'];
    final labels = <String>['Auto', 'VP8', 'VP9', 'AV1'];
    try {
      final codecsJson = jsonDecode(bind.mainSupportedHwdecodings()) as Map;
      if (codecsJson['h264'] == true) {
        keys.add('h264');
        labels.add('H264');
      }
      if (codecsJson['h265'] == true) {
        keys.add('h265');
        labels.add('H265');
      }
    } catch (e) {
      debugPrint('failed to parse supported hwdecodings, err=$e');
    }
    final value = bind.mainGetUserDefaultOption(key: kOptionCodecPreference);
    // 旧 `_optionCombo`：存的值可能已不在候选里，补进去以免下拉报错。
    if (!keys.contains(value)) {
      keys.add(value);
      labels.add(value);
    }
    return SettingRow(
      label: translate('Default Codec'),
      control: TdDropdown<String>(
        items: [for (var i = 0; i < keys.length; i++) (keys[i], translate(labels[i]))],
        value: value,
        width: 200,
        enabled: !isOptionFixed(kOptionCodecPreference),
        onChanged: (v) async {
          await bind.mainSetUserDefaultOption(
              key: kOptionCodecPreference, value: v);
          _refresh();
        },
      ),
    );
  }

  Widget _trackpadRow() {
    final p = TdPalette.of(context);
    final baseTheme = Theme.of(context);
    final initSpeed =
        (int.tryParse(bind.mainGetUserDefaultOption(key: kKeyTrackpadSpeed)) ??
            kDefaultTrackpadSpeed);
    return SettingRow(
      label: translate('Default trackpad speed'),
      control: SizedBox(
        width: 320,
        child: _goldSlider(
          context,
          Theme(
            data: baseTheme.copyWith(
              hoverColor: Colors.transparent,
              colorScheme: _tdColorScheme(context, p),
              textTheme: baseTheme.textTheme.copyWith(
                bodyLarge: TdFont.idNum.copyWith(color: p.text, fontSize: 13),
                bodyMedium: TdFont.idNum.copyWith(color: p.text, fontSize: 13),
              ),
              inputDecorationTheme: InputDecorationTheme(
                filled: true,
                fillColor: p.surface,
                isDense: true,
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: BorderSide(color: p.lineStrong, width: 1),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: BorderSide(color: p.primary, width: 1.5),
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: BorderSide(color: p.lineStrong, width: 1),
                ),
              ),
            ),
            child: TrackpadSpeedWidget(
              value: SimpleWrapper(initSpeed),
              onDebouncer: (v) {
                bind.mainSetUserDefaultOption(
                    key: kKeyTrackpadSpeed, value: v.toString());
              },
            ),
          ),
        ),
      ),
    );
  }

  /// 把全局旧的 Material 蓝色 ColorScheme 映射到金 accent。
  ColorScheme _tdColorScheme(BuildContext context, TdPalette p) {
    final base = Theme.of(context).colorScheme;
    return base.copyWith(
      primary: p.accent,
      onPrimary: p.onAccent,
      secondary: p.accent,
      onSecondary: p.onAccent,
      surface: p.surface,
      onSurface: p.text,
    );
  }

  /// 显示页里的 Slider 统一换成金 accent：金 track/thumb/tick、hairline 灰
  /// 未激活轨道、浅金 overlay（不再有 Material 蓝）。
  Widget _goldSlider(BuildContext context, Widget child) {
    final p = TdPalette.of(context);
    final base = SliderTheme.of(context);
    return SliderTheme(
      data: base.copyWith(
        activeTrackColor: p.primary,
        activeTickMarkColor: p.primary,
        thumbColor: p.primary,
        overlayColor: p.accentSoft,
        inactiveTrackColor: p.line,
        inactiveTickMarkColor: p.line,
        disabledActiveTrackColor: p.primary.withOpacity(0.45),
        disabledActiveTickMarkColor: p.primary.withOpacity(0.45),
        disabledInactiveTrackColor: p.lineSoft,
        disabledInactiveTickMarkColor: p.lineSoft,
        disabledThumbColor: p.disabled,
        valueIndicatorColor: p.accent,
        valueIndicatorTextStyle: TdFont.small.copyWith(color: p.onAccent),
        trackHeight: 4,
      ),
      child: child,
    );
  }

  Widget? _privacyImplRow() {
    // 旧页：`if (!isWeb) privacyModeImpl(context)`。
    if (isWeb) return null;
    final supported = bind.mainSupportedPrivacyModeImpls();
    late final List<dynamic> privacyModeImpls;
    try {
      privacyModeImpls = jsonDecode(supported) as List<dynamic>;
    } catch (e) {
      debugPrint('failed to parse supported privacy mode impls, err=$e');
      return null;
    }
    if (privacyModeImpls.length < 2) return null;

    const key = 'privacy-mode-impl-key';
    var value = bind.mainGetOptionSync(key: key);
    if (value.isEmpty) value = bind.mainDefaultPrivacyModeImpl();
    final keys = <String>[];
    final labels = <String>[];
    for (final impl in privacyModeImpls) {
      final d = impl as List<dynamic>;
      keys.add(d[0] as String);
      labels.add(d[1] as String);
    }
    if (!keys.contains(value)) {
      keys.insert(0, value);
      labels.insert(0, value);
    }
    return SettingRow(
      label: translate('Privacy mode'),
      control: TdDropdown<String>(
        items: [for (var i = 0; i < keys.length; i++) (keys[i], labels[i])],
        value: value,
        width: 240,
        onChanged: (v) async {
          await bind.mainSetOption(key: key, value: v);
          _refresh();
        },
      ),
    );
  }

  // ------------------------------------------------------------ 硬件编解码

  Widget _hwcodecCard() {
    final hwcodec = bind.mainHasHwcodec();
    final vram = bind.mainHasVram();
    if (!(hwcodec || vram)) return const SizedBox.shrink();
    return TdCard(
      title: translate('Hardware Codec'),
      padding: EdgeInsets.zero,
      child: _rows([
        TdSwitchRow(
          label: translate('Enable hardware codec'),
          value: mainGetBoolOptionSync(kOptionEnableHwcodec),
          enabled: !isOptionFixed(kOptionEnableHwcodec),
          onChanged: (v) async {
            await mainSetBoolOption(kOptionEnableHwcodec, v);
            if (v) {
              bind.mainCheckHwcodec();
            }
            _refresh();
          },
        ),
      ]),
    );
  }

  // ------------------------------------------- 渲染 / 壁纸（旧 other() 部分）

  Widget _renderCard() {
    final incomingOnly = bind.isIncomingOnly();
    final outgoingOnly = bind.isOutgoingOnly();
    final rows = <Widget>[
      if (!isWeb && !incomingOnly) ...[
        if (isLinux)
          _serverSwitchTooltip(
            label: translate('Always use software rendering'),
            optionKey: kOptionAllowAlwaysSoftwareRender,
            tooltip: translate('software_render_tip'),
          ),
        if (!isWeb)
          _serverSwitchTooltip(
            label: translate('Use texture rendering'),
            optionKey: kOptionTextureRender,
            tooltip: translate('texture_render_tip'),
            optGetter: bind.mainGetUseTextureRender,
            optSetter: (key, v) async {
              await bind.mainSetLocalOption(key: key, value: v ? 'Y' : 'N');
            },
          ),
        if (isWindows)
          _serverSwitchTooltip(
            label: translate('Use D3D rendering'),
            optionKey: kOptionD3DRender,
            tooltip: translate('d3d_render_tip'),
            isServer: false,
          ),
      ],
      if (isWindows && !outgoingOnly)
        _serverSwitch(
          label: translate('Capture screen using DirectX'),
          optionKey: kOptionDirectxCapture,
        ),
      if (!isWeb && !outgoingOnly) _wallpaperRow(),
    ];

    if (rows.isEmpty) return const SizedBox.shrink();
    return TdCard(
      title: translate('Other'),
      padding: EdgeInsets.zero,
      child: _rows(rows),
    );
  }

  Widget _wallpaperRow() {
    return futureBuilder(
      future: bind.mainSupportRemoveWallpaper(),
      hasData: (data) {
        if (data is! bool || data != true) return const SizedBox.shrink();
        final value = mainGetBoolOptionSync(kOptionAllowRemoveWallpaper);
        return SettingRow(
          label: translate('Remove wallpaper during incoming sessions'),
          enabled: !isOptionFixed(kOptionAllowRemoveWallpaper),
          onTap: () async {
            await mainSetBoolOption(kOptionAllowRemoveWallpaper, !value);
            _refresh();
          },
          control: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (value) ...[
                _CountDownButton(
                  label: 'Test',
                  second: 5,
                  onPressed: () {
                    bind.mainTestWallpaper(second: 5);
                  },
                ),
                const SizedBox(width: TdSpace.gap),
              ],
              IgnorePointer(
                child: _SwitchIndicator(
                  value: value,
                  enabled: !isOptionFixed(kOptionAllowRemoveWallpaper),
                  onChanged: (v) async {
                    await mainSetBoolOption(kOptionAllowRemoveWallpaper, v);
                    _refresh();
                  },
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  // ------------------------------------------------------ 20 项会话默认值

  Widget _defaultsCard() {
    final all = otherDefaultSettings();
    final children = <Widget>[];
    var first = true;
    for (final group in _kDefaultGroups.entries) {
      final items = <(String, String)>[];
      for (final key in group.value) {
        for (final e in all) {
          if (e.$2 == key) items.add(e);
        }
      }
      if (items.isEmpty) continue;
      if (!first) children.add(const TdDivider());
      first = false;
      children.add(_groupHeader(group.key));
      for (var i = 0; i < items.length; i++) {
        if (i > 0) children.add(const TdDivider());
        children.add(_defaultRow(items[i].$1, items[i].$2));
      }
    }
    if (children.isEmpty) return const SizedBox.shrink();
    return TdCard(
      title: translate('Other Default Options'),
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: children,
      ),
    );
  }

  Widget _groupHeader(String title) {
    final p = TdPalette.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(TdSpace.rowL, 14, TdSpace.rowL, 4),
      child: Text(
        title,
        style: TdFont.small
            .copyWith(color: p.muted, fontWeight: FontWeight.w600),
      ),
    );
  }

  Widget _defaultRow(String label, String key) {
    final value = getOtherDefaultSettingOption(key) == 'Y';
    final readOnly = isOtherDefaultSettingReadOnly(key);
    return TdSwitchRow(
      label: translate(label),
      value: value,
      enabled: !readOnly,
      onChanged: (b) async {
        await setOtherDefaultSettingOption(
          key,
          b ? 'Y' : (key == kOptionEnableFileCopyPaste ? 'N' : defaultOptionNo),
        );
        _refresh();
      },
    );
  }

  // ---------------------------------------------------------------- 开关行

  Widget _serverSwitch({
    required String label,
    required String optionKey,
    bool isServer = true,
    bool? fakeValue,
    bool Function()? optGetter,
    Future<void> Function(String, bool)? optSetter,
  }) {
    return _serverSwitchTooltip(
      label: label,
      optionKey: optionKey,
      isServer: isServer,
      fakeValue: fakeValue,
      optGetter: optGetter,
      optSetter: optSetter,
      tooltip: null,
    );
  }

  /// 对应旧 `_OptionCheckBox`：同样的 getter/setter 分流与 isOptionFixed 判定。
  Widget _serverSwitchTooltip({
    required String label,
    required String optionKey,
    required String? tooltip,
    bool isServer = true,
    bool? fakeValue,
    bool Function()? optGetter,
    Future<void> Function(String, bool)? optSetter,
  }) {
    bool getOpt() => optGetter != null
        ? optGetter()
        : (isServer
            ? mainGetBoolOptionSync(optionKey)
            : mainGetLocalBoolOptionSync(optionKey));

    var value = getOpt();
    var enabled = true;
    if (fakeValue != null) {
      value = fakeValue;
      enabled = false;
    }

    final row = TdSwitchRow(
      label: label,
      value: value,
      enabled: enabled && !isOptionFixed(optionKey),
      onChanged: (v) async {
        if (optSetter != null) {
          await optSetter(optionKey, v);
        } else if (isServer) {
          await mainSetBoolOption(optionKey, v);
        } else {
          await mainSetLocalBoolOption(optionKey, v);
        }
        _refresh();
      },
    );
    return tooltip == null ? row : Tooltip(message: tooltip, child: row);
  }
}

/// 和 TdSwitchRow 里那个 Switch 外观一致，用于"开关 + 行内按钮"的组合行。
class _SwitchIndicator extends StatelessWidget {
  final bool value;
  final bool enabled;
  final ValueChanged<bool>? onChanged;

  const _SwitchIndicator({
    Key? key,
    required this.value,
    this.enabled = true,
    this.onChanged,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final p = TdPalette.of(context);
    return Switch(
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
    );
  }
}

/// 复刻旧 `_CountDownButton`：点一次息五秒，期间显示剩余秒数。
class _CountDownButton extends StatefulWidget {
  final String label;
  final int second;
  final VoidCallback? onPressed;

  const _CountDownButton({
    Key? key,
    required this.label,
    required this.second,
    required this.onPressed,
  }) : super(key: key);

  @override
  State<_CountDownButton> createState() => _CountDownButtonState();
}

class _CountDownButtonState extends State<_CountDownButton> {
  bool _disabled = false;
  late int _countdown = widget.second;
  Timer? _timer;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return TdButton(
      label: _disabled ? '$_countdown s' : translate(widget.label),
      variant: TdButtonVariant.secondary,
      onPressed: _disabled
          ? null
          : () {
              widget.onPressed?.call();
              setState(() {
                _disabled = true;
                _countdown = widget.second;
              });
              _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
                if (!mounted) {
                  timer.cancel();
                  return;
                }
                if (_countdown <= 0) {
                  timer.cancel();
                  setState(() => _disabled = false);
                } else {
                  setState(() => _countdown--);
                }
              });
            },
    );
  }
}
