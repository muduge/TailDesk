import 'dart:async';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:taildesk/common.dart';
import 'package:taildesk/common/shared_state.dart';
import 'package:taildesk/common/widgets/session_ui.dart';
import 'package:taildesk/common/widgets/toolbar.dart';
import 'package:taildesk/consts.dart';
import 'package:taildesk/models/chat_model.dart';
import 'package:taildesk/models/model.dart';
import 'package:taildesk/models/platform_model.dart';
import 'package:taildesk/models/state_model.dart';
import 'package:window_manager/window_manager.dart';

/// 会话控制中心的 9 个分组（顺序与设计稿左导航一致）。
enum SessionControlGroup {
  screen,
  quality,
  window,
  audio,
  input,
  effects,
  security,
  connection,
  session,
}

extension SessionControlGroupX on SessionControlGroup {
  String get label => switch (this) {
        SessionControlGroup.screen => '屏幕',
        SessionControlGroup.quality => '画质',
        SessionControlGroup.window => '窗口',
        SessionControlGroup.audio => '声音',
        SessionControlGroup.input => '输入',
        SessionControlGroup.effects => '显示效果',
        SessionControlGroup.security => '安全',
        SessionControlGroup.connection => '连接质量',
        SessionControlGroup.session => '会话',
      };

  IconData get icon => switch (this) {
        SessionControlGroup.screen => Icons.desktop_windows_outlined,
        SessionControlGroup.quality => Icons.tune,
        SessionControlGroup.window => Icons.crop_square,
        SessionControlGroup.audio => Icons.volume_up_outlined,
        SessionControlGroup.input => Icons.keyboard_outlined,
        SessionControlGroup.effects => Icons.auto_awesome_outlined,
        SessionControlGroup.security => Icons.shield_outlined,
        SessionControlGroup.connection => Icons.network_check,
        SessionControlGroup.session => Icons.forum_outlined,
      };

  static SessionControlGroup fromIndex(int? i) {
    if (i == null || i < 0 || i >= SessionControlGroup.values.length) {
      return SessionControlGroup.screen;
    }
    return SessionControlGroup.values[i];
  }
}

/// 计时文本 00:42:11 / 42:11。
String formatSessionElapsed(Duration d) {
  final h = d.inHours;
  final m = d.inMinutes.remainder(60);
  final s = d.inSeconds.remainder(60);
  String two(int v) => v.toString().padLeft(2, '0');
  return h > 0 ? '${two(h)}:${two(m)}:${two(s)}' : '${two(m)}:${two(s)}';
}

/// 上次打开的分组（记住上次分组）。
const String _kLocalOptionControlGroup = 'session-control-group';
const String _kLocalOptionLegacyToolbar = 'session-legacy-toolbar';

SessionControlGroup loadLastGroup() {
  final raw = bind.getLocalFlutterOption(k: _kLocalOptionControlGroup);
  return SessionControlGroupX.fromIndex(int.tryParse(raw));
}

void saveLastGroup(SessionControlGroup g) {
  bind.setLocalFlutterOption(
      k: _kLocalOptionControlGroup, v: g.index.toString());
}

/// 经典浮动工具栏是否显示（默认隐藏：顶部一体化栏取代它）。
bool loadLegacyToolbarVisible() =>
    bind.getLocalFlutterOption(k: _kLocalOptionLegacyToolbar) == 'Y';

void saveLegacyToolbarVisible(bool v) {
  bind.setLocalFlutterOption(k: _kLocalOptionLegacyToolbar, v: v ? 'Y' : 'N');
}

/// 控制中心主体：左导航（竖排或横排 chips）+ 右侧设置列表。
///
/// 桌面/平板用竖排导航；手机用横排 chips（见 [horizontalNav]）。
class SessionControlCenterBody extends StatefulWidget {
  final FFI ffi;
  final String id;
  final bool horizontalNav;
  final double rowHeight;
  final SessionControlGroup initialGroup;
  final ValueChanged<SessionControlGroup>? onGroupChanged;
  final VoidCallback? onDisconnect;
  final ValueChanged<bool>? onCollapseBar;
  final bool barCollapsed;
  final VoidCallback? onToggleLegacyToolbar;
  final bool legacyToolbarVisible;
  final Duration Function()? sessionDuration;

  const SessionControlCenterBody({
    Key? key,
    required this.ffi,
    required this.id,
    this.horizontalNav = false,
    this.rowHeight = 32,
    this.initialGroup = SessionControlGroup.screen,
    this.onGroupChanged,
    this.onDisconnect,
    this.onCollapseBar,
    this.barCollapsed = false,
    this.onToggleLegacyToolbar,
    this.legacyToolbarVisible = false,
    this.sessionDuration,
  }) : super(key: key);

  @override
  State<SessionControlCenterBody> createState() =>
      _SessionControlCenterBodyState();
}

class _SessionControlCenterBodyState extends State<SessionControlCenterBody> {
  late SessionControlGroup _group = widget.initialGroup;
  late Future<List<Widget>> _future;
  Timer? _refreshTimer;

  SessionID get _sid => widget.ffi.sessionId;

  @override
  void initState() {
    super.initState();
    _future = _buildContent();
    // 质量监视数据 / 录屏状态是 ChangeNotifier，不监听的话「连接质量」和
    // 「录屏」会永远停在打开那一刻的快照。
    widget.ffi.qualityMonitorModel.addListener(_onLiveModelChanged);
    widget.ffi.recordingModel.addListener(_onLiveModelChanged);
  }

  @override
  void didUpdateWidget(covariant SessionControlCenterBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.ffi != widget.ffi || oldWidget.id != widget.id) {
      if (oldWidget.ffi != widget.ffi) {
        oldWidget.ffi.qualityMonitorModel.removeListener(_onLiveModelChanged);
        oldWidget.ffi.recordingModel.removeListener(_onLiveModelChanged);
        widget.ffi.qualityMonitorModel.addListener(_onLiveModelChanged);
        widget.ffi.recordingModel.addListener(_onLiveModelChanged);
      }
      _future = _buildContent();
    }
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    widget.ffi.qualityMonitorModel.removeListener(_onLiveModelChanged);
    widget.ffi.recordingModel.removeListener(_onLiveModelChanged);
    super.dispose();
  }

  /// 质量数据或录屏状态变化时，刷新当前正在显示的相关分组（节流到 _scheduleRefresh）。
  void _onLiveModelChanged() {
    if (!mounted) return;
    if (_group == SessionControlGroup.connection ||
        _group == SessionControlGroup.session) {
      _scheduleRefresh();
    }
  }

  /// 交互后延迟重拉一次分组内容，把乐观 UI 对齐回会话真实状态。
  void _scheduleRefresh() {
    _refreshTimer?.cancel();
    _refreshTimer = Timer(const Duration(milliseconds: 220), () {
      if (mounted) setState(() => _future = _buildContent());
    });
  }

  void _select(SessionControlGroup g) {
    if (g == _group) return;
    setState(() {
      _group = g;
      _future = _buildContent();
    });
    saveLastGroup(g);
    widget.onGroupChanged?.call(g);
  }

  // --------------------------------------------------------------- 行构建器
  TextStyle _labelStyle(bool enabled) => TextStyle(
        fontSize: 11.5,
        color: enabled ? SessionColors.text : SessionColors.textFaint,
      );

  Widget _row(Widget child, {VoidCallback? onTap, Color? background}) {
    return SessionRow(
      height: widget.rowHeight,
      onTap: onTap,
      background: background,
      child: child,
    );
  }

  Widget _toggleWidget(TToggleMenu menu) {
    final enabled = menu.onChanged != null;
    return _row(
      Row(children: [
        Expanded(
          child: DefaultTextStyle(
            style: _labelStyle(enabled),
            overflow: TextOverflow.ellipsis,
            child: menu.child,
          ),
        ),
        SessionSwitch(value: menu.value, onChanged: menu.onChanged),
      ]),
      onTap: enabled
          ? () {
              menu.onChanged!(!menu.value);
              _scheduleRefresh();
            }
          : null,
    );
  }

  Widget _radioWidget(TRadioMenu<String> menu, {String? trailing}) {
    final enabled = menu.onChanged != null;
    final selected = menu.value == menu.groupValue;
    return _row(
      Row(children: [
        _radioDot(selected),
        const SizedBox(width: 8),
        Expanded(
          child: DefaultTextStyle(
            style: TextStyle(
              fontSize: 11.5,
              color: enabled
                  ? (selected ? SessionColors.accent : SessionColors.text)
                  : SessionColors.textFaint,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
            ),
            overflow: TextOverflow.ellipsis,
            child: menu.child,
          ),
        ),
        if (trailing != null)
          Text(trailing, style: sessionMono(10, color: SessionColors.textFaint)),
      ]),
      onTap: enabled
          ? () {
              menu.onChanged!(menu.value);
              _scheduleRefresh();
            }
          : null,
    );
  }

  Widget _radioDot(bool selected) {
    return Container(
      width: 13,
      height: 13,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(
          color: selected ? SessionColors.accent : const Color(0x42FFFFFF),
          width: 1.5,
        ),
      ),
      child: selected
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
    );
  }

  Widget _textWidget(TTextMenu menu) {
    final enabled = menu.onPressed != null;
    return _row(
      DefaultTextStyle(
        style: _labelStyle(enabled),
        overflow: TextOverflow.ellipsis,
        child: menu.getChild(),
      ),
      onTap: menu.onPressed,
    );
  }

  /// 会话布尔开关（sessionToggleOption 语义）。
  Widget _optionToggle(String label, String option,
      {bool enabled = true, ValueChanged<bool>? after, String? trailing}) {
    final value =
        bind.sessionGetToggleOptionSync(sessionId: _sid, arg: option);
    return SessionSwitchRow(
      label: label,
      value: value,
      height: widget.rowHeight,
      trailing: trailing,
      onChanged: !enabled
          ? null
          : (v) async {
              await bind.sessionToggleOption(sessionId: _sid, value: option);
              after?.call(v);
              _scheduleRefresh();
            },
    );
  }

  Widget _action(String label,
      {VoidCallback? onTap,
      IconData? icon,
      bool danger = false,
      String? trailing,
      bool active = false}) {
    return SessionActionRow(
      label: label,
      icon: icon,
      onTap: onTap,
      danger: danger,
      trailing: trailing,
      active: active,
      height: widget.rowHeight,
    );
  }

  // ------------------------------------------------------------- 内容分派
  Future<List<Widget>> _buildContent() async {
    try {
      switch (_group) {
        case SessionControlGroup.screen:
          return _screen();
        case SessionControlGroup.quality:
          return await _quality();
        case SessionControlGroup.window:
          return _window();
        case SessionControlGroup.audio:
          return _audio();
        case SessionControlGroup.input:
          return await _input();
        case SessionControlGroup.effects:
          return await _effects();
        case SessionControlGroup.security:
          return _security();
        case SessionControlGroup.connection:
          return _connection();
        case SessionControlGroup.session:
          return _session();
      }
    } catch (e) {
      debugPrint('control center group ${_group.name} failed: $e');
      return [
        const SessionSectionHeader('无法读取该分组'),
        SessionStatRow(label: '$e', value: '—'),
      ];
    }
  }

  // --------------------------------------------------------------- 屏幕
  List<Widget> _screen() {
    final pi = widget.ffi.ffiModel.pi;
    final cur = CurrentDisplayState.find(widget.id).value;
    final rows = <Widget>[const SessionSectionHeader('显示器')];
    final displays = pi.displays;
    for (var i = 0; i < displays.length; i++) {
      final d = displays[i];
      rows.add(SessionRadioRow(
        label: '显示器 ${i + 1}',
        selected: cur == i,
        height: widget.rowHeight,
        trailing: '${d.width}×${d.height}',
        onTap: () => _switchDisplay(i),
      ));
    }
    if (displays.length > 1) {
      rows.add(SessionRadioRow(
        label: '全部显示器',
        selected: cur == kAllDisplayValue,
        height: widget.rowHeight,
        onTap: () => _switchDisplay(kAllDisplayValue),
      ));
    }
    rows.add(const SessionDivider());
    rows.add(const SessionSectionHeader('多屏'));
    final individual = bind.sessionGetDisplaysAsIndividualWindows(
            sessionId: _sid) ==
        'Y';
    rows.add(SessionSwitchRow(
      label: '独立窗口',
      value: individual,
      height: widget.rowHeight,
      onChanged: (v) => bind.sessionSetDisplaysAsIndividualWindows(
          sessionId: _sid, value: v ? 'Y' : 'N'),
    ));
    final all = bind.sessionGetUseAllMyDisplaysForTheRemoteSession(
            sessionId: _sid) ==
        'Y';
    rows.add(SessionSwitchRow(
      label: '用全部显示器',
      value: all,
      height: widget.rowHeight,
      onChanged: (v) => bind.sessionSetUseAllMyDisplaysForTheRemoteSession(
          sessionId: _sid, value: v ? 'Y' : 'N'),
    ));
    return rows;
  }

  void _switchDisplay(int display) {
    final pi = widget.ffi.ffiModel.pi;
    final individual = bind.sessionGetDisplaysAsIndividualWindows(
            sessionId: _sid) ==
        'Y';
    if (individual && display >= 0) {
      openMonitorInNewTabOrWindow(display, widget.id, pi);
    } else {
      openMonitorInTheSameTab(display, widget.ffi, pi);
    }
    // 单选行是本地乐观状态；切换后重拉一次，让未选中的行取消高亮。
    _scheduleRefresh();
  }

  // --------------------------------------------------------------- 画质
  Future<List<Widget>> _quality() async {
    final rows = <Widget>[const SessionSectionHeader('质量档位')];
    final qualities = await toolbarImageQuality(context, widget.id, widget.ffi);
    const english = {
      kRemoteImageQualityBest: 'Good',
      kRemoteImageQualityBalanced: 'Balanced',
      kRemoteImageQualityLow: 'Reaction',
      kRemoteImageQualityCustom: 'Custom',
    };
    for (final q in qualities) {
      rows.add(_radioWidget(q, trailing: english[q.value]));
    }

    rows.add(const SessionDivider());
    rows.add(const SessionSectionHeader('色彩与编码'));

    // 真彩 4:4:4：仅 AV1/VP9 且对端 >= 1.2.4 时可用（与旧工具栏一致）。
    final codecFormat = widget.ffi.qualityMonitorModel.data.codecFormat;
    final pi = widget.ffi.ffiModel.pi;
    final i444Supported = versionCmp(pi.version, '1.2.4') >= 0 &&
        (codecFormat == 'AV1' || codecFormat == 'VP9');
    rows.add(_optionToggle(
      '真彩模式 4:4:4',
      'i444',
      enabled: i444Supported,
      after: (_) => bind.sessionChangePreferCodec(sessionId: _sid),
    ));

    // 编解码器：复用 toolbarCodec 的能力探测与权限判定。
    final codecs = await toolbarCodec(context, widget.id, widget.ffi);
    if (codecs.isNotEmpty) {
      final selected = codecs
          .where((m) => m.value == m.groupValue)
          .map((m) => m.value)
          .toList();
      rows.add(_row(
        Row(children: [
          const Expanded(
            child: Text('编解码器',
                style:
                    TextStyle(fontSize: 11.5, color: SessionColors.text)),
          ),
          SessionSegmented<String>(
            // 只展示真正可选的编码；不可用的（onChanged==null）放进来会被点亮却发不出去。
            options: codecs
                .where((m) => m.onChanged != null)
                .map((m) => (m.value, _textOf(m.child)))
                .toList(),
            value: selected.isEmpty ? null : selected.first,
            onChanged: (v) {
              for (final m in codecs) {
                if (m.value == v) {
                  m.onChanged?.call(v);
                  break;
                }
              }
            },
          ),
        ]),
      ));
    } else {
      rows.add(SessionStatRow(label: '编解码器', value: '—'));
    }

    // 硬件编码：全局选项（与设置页同一份）。
    rows.add(SessionSwitchRow(
      label: '硬件编码',
      value: mainGetBoolOptionSync(kOptionEnableHwcodec),
      height: widget.rowHeight,
      onChanged: (v) async {
        await bind.mainSetOption(
            key: kOptionEnableHwcodec,
            value: bool2option(kOptionEnableHwcodec, v));
        bind.mainCheckHwcodec();
      },
    ));

    // 帧率上限：写入会话自定义帧率，并把质量档位切到「自定义」。
    final fpsRaw =
        await bind.sessionGetOption(sessionId: _sid, arg: 'custom-fps');
    final fps = (double.tryParse(fpsRaw ?? '') ?? kDefaultFps).round();
    final fpsOptions = <(int, String)>[
      (30, '30'),
      (60, '60'),
      (120, '120'),
      (144, '144'),
    ];
    int? fpsSelected;
    for (final opt in fpsOptions) {
      if ((opt.$1 - fps).abs() <= 2) {
        fpsSelected = opt.$1;
        break;
      }
    }
    rows.add(_row(
      Row(children: [
        const Expanded(
          child: Text('帧率上限',
              style: TextStyle(fontSize: 11.5, color: SessionColors.text)),
        ),
        SessionSegmented<int>(
          options: fpsOptions,
          value: fpsSelected,
          onChanged: (v) async {
            await bind.sessionSetCustomFps(sessionId: _sid, fps: v);
            await bind.sessionSetImageQuality(
                sessionId: _sid, value: kRemoteImageQualityCustom);
            if (mounted) setState(() => _future = _buildContent());
          },
        ),
      ]),
    ));

    // 自定义画质：量化质量（quality）+ 目标码率（只读，来自质量监视器）。
    final custom = await bind.sessionGetCustomImageQuality(sessionId: _sid);
    final quality = custom != null && custom.isNotEmpty
        ? custom[0].toDouble().clamp(kMinQuality, kMaxQuality).toDouble()
        : kDefaultQuality;
    rows.add(SessionSliderRow(
      label: '量化质量',
      value: quality,
      min: kMinQuality,
      max: kMaxQuality,
      height: widget.rowHeight,
      onChanged: (v) async {
        await bind.sessionSetCustomImageQuality(
            sessionId: _sid, value: v.round());
        await bind.sessionSetImageQuality(
            sessionId: _sid, value: kRemoteImageQualityCustom);
        _scheduleRefresh();
      },
    ));
    rows.add(SessionStatRow(
      label: '目标码率',
      value: _orDash(widget.ffi.qualityMonitorModel.data.targetBitrate),
      height: widget.rowHeight,
    ));
    return rows;
  }

  String _textOf(Widget w) {
    if (w is Text) return w.data ?? '';
    return '';
  }

  // --------------------------------------------------------------- 窗口
  List<Widget> _window() {
    final rows = <Widget>[
      const SessionSectionHeader('窗口行为'),
      _AlwaysOnTopRow(height: widget.rowHeight),
      SessionSwitchRow(
        label: '全屏',
        value: stateGlobal.fullscreen.value,
        height: widget.rowHeight,
        onChanged: (v) => stateGlobal.setFullscreen(v),
      ),
      SessionSwitchRow(
        label: '折叠顶部栏',
        value: widget.barCollapsed,
        height: widget.rowHeight,
        onChanged: (v) => widget.onCollapseBar?.call(v),
      ),
      const SessionDivider(),
      const SessionSectionHeader('兼容'),
      SessionSwitchRow(
        label: '经典浮动工具栏',
        value: widget.legacyToolbarVisible,
        height: widget.rowHeight,
        onChanged: (v) => widget.onToggleLegacyToolbar?.call(),
      ),
    ];
    return rows;
  }

  // --------------------------------------------------------------- 声音
  List<Widget> _audio() {
    final perms = widget.ffi.ffiModel.permissions;
    final muted =
        bind.sessionGetToggleOptionSync(sessionId: _sid, arg: 'disable-audio');
    final inVoice = [
      VoiceCallStatus.waitingForResponse,
      VoiceCallStatus.connected,
    ].contains(widget.ffi.chatModel.voiceCallStatus.value);
    return [
      const SessionSectionHeader('音频'),
      SessionSwitchRow(
        label: '远端声音',
        value: !muted,
        height: widget.rowHeight,
        onChanged: perms['audio'] != false
            ? (v) {
                bind.sessionToggleOption(
                    sessionId: _sid, value: 'disable-audio');
                _scheduleRefresh();
              }
            : null,
      ),
      const SessionDivider(),
      const SessionSectionHeader('通话'),
      _action(
        inVoice ? '结束语音通话' : '语音通话',
        icon: inVoice ? Icons.call_end : Icons.call_outlined,
        danger: inVoice,
        active: inVoice,
        onTap: () {
          if (inVoice) {
            bind.sessionCloseVoiceCall(sessionId: _sid);
          } else {
            bind.sessionRequestVoiceCall(sessionId: _sid);
          }
        },
      ),
    ];
  }

  // --------------------------------------------------------------- 输入
  Future<List<Widget>> _input() async {
    final rows = <Widget>[const SessionSectionHeader('键盘布局')];
    final mode =
        await bind.sessionGetKeyboardMode(sessionId: _sid) ?? kKeyLegacyMode;
    final modes = <(String, String, String)>[
      (kKeyLegacyMode, '兼容模式', 'legacy'),
      (kKeyMapMode, '映射模式', 'map'),
      (kKeyTranslateMode, '翻译模式', 'translate'),
    ];
    for (final m in modes) {
      final supported = bind.sessionIsKeyboardModeSupported(
          sessionId: _sid, mode: m.$1);
      rows.add(SessionRadioRow(
        label: m.$2,
        selected: mode == m.$1,
        height: widget.rowHeight,
        trailing: m.$3,
        onTap: supported
            ? () async {
                await bind.sessionSetKeyboardMode(sessionId: _sid, value: m.$1);
                if (mounted) setState(() => _future = _buildContent());
              }
            : null,
      ));
    }

    rows.add(const SessionDivider());
    rows.add(const SessionSectionHeader('指针'));
    final speed =
        (await bind.sessionGetTrackpadSpeed(sessionId: _sid)) ?? kDefaultTrackpadSpeed;
    rows.add(SessionSliderRow(
      label: '触摸板速度',
      value: speed.toDouble(),
      min: kMinTrackpadSpeed.toDouble(),
      max: kMaxTrackpadSpeed.toDouble(),
      height: widget.rowHeight,
      onChanged: (v) =>
          bind.sessionSetTrackpadSpeed(sessionId: _sid, value: v.round()),
    ));

    // 滚轮反转 / 左右键交换（复用旧工具栏的判定与回调）。
    for (final t in toolbarKeyboardToggles(widget.ffi)) {
      rows.add(_toggleWidget(t));
    }

    rows.add(const SessionDivider());
    rows.add(const SessionSectionHeader('按键'));
    final ffiModel = widget.ffi.ffiModel;
    final pi = ffiModel.pi;
    rows.add(_action(
      'Ctrl + Alt + Del',
      icon: Icons.keyboard_command_key,
      trailing: 'Ctrl+Alt+Del',
      onTap: !ffiModel.viewOnly &&
              ffiModel.keyboard &&
              (pi.platform == kPeerPlatformLinux || pi.sasEnabled)
          ? () => bind.sessionCtrlAltDel(sessionId: _sid)
          : null,
    ));
    rows.add(_action(
      'Insert Lock',
      icon: Icons.lock_outline,
      onTap: !ffiModel.viewOnly && ffiModel.keyboard
          ? () => bind.sessionLockScreen(sessionId: _sid)
          : null,
    ));
    return rows;
  }

  // ----------------------------------------------------------- 显示效果
  Future<List<Widget>> _effects() async {
    final ffiModel = widget.ffi.ffiModel;
    final rows = <Widget>[
      const SessionSectionHeader('观看'),
      SessionSwitchRow(
        label: '观看模式',
        value: ffiModel.viewOnly,
        height: widget.rowHeight,
        onChanged: (v) async {
          await bind.sessionToggleOption(
              sessionId: _sid, value: kOptionToggleViewOnly);
          ffiModel.setViewOnly(widget.id, v);
          if (mounted) setState(() {});
        },
      ),
    ];
    // 光标相关（显示远端光标 / 跟随 / 跟随窗口 / 放大光标）。
    for (final t in await toolbarCursor(context, widget.id, widget.ffi)) {
      rows.add(_toggleWidget(t));
    }
    rows.add(const SessionDivider());
    rows.add(const SessionSectionHeader('监视与滚动'));
    rows.add(_optionToggle(
      '质量监视器',
      'show-quality-monitor',
      after: (_) =>
          widget.ffi.qualityMonitorModel.checkShowQualityMonitor(_sid),
    ));
    final scrollStyle =
        await bind.sessionGetScrollStyle(sessionId: _sid) ?? kRemoteScrollStyleAuto;
    final scrollOptions = <(String, String)>[
      (kRemoteScrollStyleAuto, '自动'),
      (kRemoteScrollStyleBar, '滚动条'),
      (kRemoteScrollStyleEdge, '边缘'),
    ];
    rows.add(_row(
      Row(children: [
        const Expanded(
          child: Text('滚动条模式',
              style: TextStyle(fontSize: 11.5, color: SessionColors.text)),
        ),
        SessionSegmented<String>(
          options: scrollOptions,
          value: scrollStyle,
          onChanged: (v) => bind.sessionSetScrollStyle(
              sessionId: _sid, value: v).then((_) {
            if (mounted) setState(() => _future = _buildContent());
          }),
        ),
      ]),
    ));

    rows.add(const SessionDivider());
    rows.add(const SessionSectionHeader('缩放'));
    for (final v in await toolbarViewStyle(context, widget.id, widget.ffi)) {
      rows.add(_radioWidget(v));
    }
    return rows;
  }

  // --------------------------------------------------------------- 安全
  List<Widget> _security() {
    final ffiModel = widget.ffi.ffiModel;
    final pi = ffiModel.pi;
    final rows = <Widget>[const SessionSectionHeader('隐私')];
    try {
      final privacy =
          toolbarPrivacyMode(PrivacyModeState.find(widget.id), context, widget.id, widget.ffi);
      for (final t in privacy) {
        rows.add(_toggleWidget(t));
      }
    } catch (e) {
      debugPrint('privacy mode menu failed: $e');
    }
    rows.add(const SessionDivider());
    rows.add(const SessionSectionHeader('锁定'));
    rows.add(SessionSwitchRow(
      label: '锁定键鼠',
      value: BlockInputState.find(widget.id).value,
      height: widget.rowHeight,
      onChanged: (pi.platform == kPeerPlatformWindows &&
              ffiModel.permissions['block_input'] != false)
          ? (v) {
              final state = BlockInputState.find(widget.id);
              bind.sessionToggleOption(
                  sessionId: _sid, value: '${v ? '' : 'un'}block-input');
              state.value = v;
            }
          : null,
    ));
    rows.add(_optionToggle(
      '会话结束后锁定',
      'lock-after-session-end',
      enabled: !ffiModel.viewOnly && ffiModel.keyboard,
    ));
    return rows;
  }

  // ----------------------------------------------------------- 连接质量
  List<Widget> _connection() {
    final pi = widget.ffi.ffiModel.pi;
    final conn = ConnectionTypeState.find(widget.id);
    final data = widget.ffi.qualityMonitorModel.data;
    String resolution = '—';
    final cur = pi.currentDisplay;
    if (cur >= 0 && cur < pi.displays.length) {
      resolution = '${pi.displays[cur].width}×${pi.displays[cur].height}';
    } else if (cur == kAllDisplayValue) {
      resolution = '全部显示器';
    }
    return [
      const SessionSectionHeader('链路'),
      Obx(() => SessionStatRow(
            label: '路径',
            value: _orDash(
                tailDeskConnectionLabel(conn.stream_type.value) == null
                    ? null
                    : translate(
                        tailDeskConnectionLabel(conn.stream_type.value)!)),
            height: widget.rowHeight,
          )),
      SessionStatRow(
        label: '延迟',
        value: _orDash(data.delay),
        height: widget.rowHeight,
      ),
      SessionStatRow(
        label: '丢包',
        value: '—',
        height: widget.rowHeight,
      ),
      const SessionDivider(),
      const SessionSectionHeader('画面'),
      SessionStatRow(label: '分辨率', value: resolution, height: widget.rowHeight),
      SessionStatRow(
        label: 'FPS',
        value: _orDash(data.fps),
        height: widget.rowHeight,
      ),
      SessionStatRow(
        label: '码率',
        value: _orDash(data.speed),
        height: widget.rowHeight,
      ),
      SessionStatRow(
        label: '编码',
        value: data.codecFormat == null
            ? '—'
            : '${data.codecFormat}${data.chroma == null ? '' : ' · ${data.chroma}'}',
        height: widget.rowHeight,
      ),
      const SessionDivider(),
      const SessionSectionHeader('会话'),
      SessionStatRow(
        label: '时长',
        value: formatSessionElapsed(
            widget.sessionDuration?.call() ?? Duration.zero),
        height: widget.rowHeight,
      ),
    ];
  }

  String _orDash(String? v) =>
      (v == null || v.isEmpty || v == 'null') ? '—' : v;

  // --------------------------------------------------------------- 会话
  List<Widget> _session() {
    final ffi = widget.ffi;
    final recording = ffi.recordingModel.start;
    final rows = <Widget>[
      const SessionSectionHeader('协作'),
      _action(
        '文本聊天',
        icon: Icons.chat_bubble_outline,
        onTap: () {
          ffi.chatModel
              .changeCurrentKey(MessageKey(widget.id, ChatModel.clientModeID));
          ffi.chatModel.toggleChatOverlay(requestSoftKeyboard: false);
        },
      ),
      _action(
        recording ? '停止录屏' : '录屏',
        icon: recording ? Icons.stop_circle_outlined : Icons.videocam_outlined,
        danger: recording,
        active: recording,
        onTap: () {
          ffi.recordingModel.toggle();
          // recordingModel 变化也会触发 _onLiveModelChanged；这里再兜底刷新一次。
          _scheduleRefresh();
        },
      ),
    ];
    // 文件传输 / 摄像头 / 终端 / 端口映射 / 重启 / 刷新 / 截图 / 锁屏 等。
    try {
      final controls = toolbarControls(context, widget.id, ffi);
      if (controls.isNotEmpty) {
        rows.add(const SessionDivider());
        rows.add(const SessionSectionHeader('工具'));
        for (final c in controls) {
          rows.add(_textWidget(c));
        }
      }
    } catch (e) {
      debugPrint('toolbar controls failed: $e');
    }
    rows.add(const SessionDivider());
    rows.add(_action(
      '断开连接',
      icon: Icons.link_off,
      danger: true,
      onTap: widget.onDisconnect,
    ));
    return rows;
  }

  // --------------------------------------------------------------- build
  @override
  Widget build(BuildContext context) {
    final content = FutureBuilder<List<Widget>>(
      future: _future,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(
            child: SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: SessionColors.accent,
              ),
            ),
          );
        }
        final rows = snapshot.data ?? const <Widget>[];
        return ListView(
          padding: const EdgeInsets.only(bottom: 8),
          children: rows,
        );
      },
    );

    if (widget.horizontalNav) {
      return Column(
        children: [
          SizedBox(
            height: 40,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              children: SessionControlGroup.values
                  .map((g) => _NavChip(
                        group: g,
                        selected: g == _group,
                        onTap: () => _select(g),
                      ))
                  .toList(),
            ),
          ),
          const SessionDivider(indent: 0),
          Expanded(child: content),
        ],
      );
    }

    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          width: kSessionPanelNavWidth,
          decoration: const BoxDecoration(
            border: Border(right: BorderSide(color: SessionColors.divider)),
          ),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(5, 7, 5, 7),
            children: SessionControlGroup.values
                .map((g) => _NavItem(
                      group: g,
                      selected: g == _group,
                      onTap: () => _select(g),
                    ))
                .toList(),
          ),
        ),
        Expanded(child: content),
      ],
    );
  }
}

class _NavItem extends StatefulWidget {
  final SessionControlGroup group;
  final bool selected;
  final VoidCallback onTap;

  const _NavItem({
    Key? key,
    required this.group,
    required this.selected,
    required this.onTap,
  }) : super(key: key);

  @override
  State<_NavItem> createState() => _NavItemState();
}

class _NavItemState extends State<_NavItem> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: widget.onTap,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: Container(
          height: 27,
          margin: const EdgeInsets.only(bottom: 1),
          padding: const EdgeInsets.symmetric(horizontal: 9),
          decoration: BoxDecoration(
            color: widget.selected
                ? SessionColors.accentSoft
                : (_hover ? SessionColors.hover : Colors.transparent),
            borderRadius: BorderRadius.circular(6),
          ),
          alignment: Alignment.centerLeft,
          child: Text(
            widget.group.label,
            style: TextStyle(
              fontSize: 11.5,
              color: widget.selected
                  ? SessionColors.accent
                  : SessionColors.textMuted,
              fontWeight:
                  widget.selected ? FontWeight.w600 : FontWeight.w400,
            ),
          ),
        ),
      ),
    );
  }
}

class _NavChip extends StatelessWidget {
  final SessionControlGroup group;
  final bool selected;
  final VoidCallback onTap;

  const _NavChip({
    Key? key,
    required this.group,
    required this.selected,
    required this.onTap,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(right: 6, top: 6, bottom: 6),
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected
                ? SessionColors.accentSoft
                : SessionColors.control,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: selected
                  ? SessionColors.accent.withOpacity(0.5)
                  : Colors.transparent,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(group.icon,
                  size: 13,
                  color: selected
                      ? SessionColors.accent
                      : SessionColors.textMuted),
              const SizedBox(width: 5),
              Text(
                group.label,
                style: TextStyle(
                  fontSize: 11.5,
                  color: selected
                      ? SessionColors.accent
                      : SessionColors.textMuted,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 桌面 / 平板形态的控制中心面板（右上角浮层，352 宽）。
class SessionControlCenterPanel extends StatelessWidget {
  final FFI ffi;
  final String id;
  final VoidCallback onClose;
  final VoidCallback? onDisconnect;
  final ValueChanged<bool>? onCollapseBar;
  final bool barCollapsed;
  final VoidCallback? onToggleLegacyToolbar;
  final bool legacyToolbarVisible;
  final Duration Function()? sessionDuration;
  final SessionControlGroup initialGroup;
  final ValueChanged<SessionControlGroup>? onGroupChanged;
  final double rowHeight;
  final double maxHeight;

  const SessionControlCenterPanel({
    Key? key,
    required this.ffi,
    required this.id,
    required this.onClose,
    this.onDisconnect,
    this.onCollapseBar,
    this.barCollapsed = false,
    this.onToggleLegacyToolbar,
    this.legacyToolbarVisible = false,
    this.sessionDuration,
    this.initialGroup = SessionControlGroup.screen,
    this.onGroupChanged,
    this.rowHeight = 32,
    this.maxHeight = kSessionPanelMaxHeight,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;
    final maxAvailableHeight =
        (size.height - 100.0) < 280.0 ? 280.0 : (size.height - 100.0);
    final height =
        maxHeight < maxAvailableHeight ? maxHeight : maxAvailableHeight;
    final maxAvailableWidth =
        (size.width - 24.0) < 280.0 ? 280.0 : (size.width - 24.0);
    final width =
        kSessionPanelWidth < maxAvailableWidth ? kSessionPanelWidth : maxAvailableWidth;
    final alias = bind.mainGetPeerOptionSync(id: id, key: 'alias');
    final name = getDesktopTabLabel(id, alias);
    final elapsed = formatSessionElapsed(sessionDuration?.call() ?? Duration.zero);
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: SessionColors.panel,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0x1FFFFFFF)),
        boxShadow: const [
          BoxShadow(
            color: Color(0x8C000000),
            blurRadius: 44,
            offset: Offset(0, 18),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: Column(
          children: [
            Container(
              height: 40,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              decoration: const BoxDecoration(
                border:
                    Border(bottom: BorderSide(color: SessionColors.divider)),
              ),
              child: Row(
                children: [
                  const Text('控制中心',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: SessionColors.text,
                      )),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '$name · $elapsed',
                      style: const TextStyle(
                          fontSize: 11, color: Color(0x6BFFFFFF)),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  SessionBarIconButton(
                    icon: Icons.close,
                    tooltip: '关闭 (Esc)',
                    size: 24,
                    onTap: onClose,
                  ),
                ],
              ),
            ),
            Expanded(
              child: SessionControlCenterBody(
                ffi: ffi,
                id: id,
                initialGroup: initialGroup,
                onGroupChanged: onGroupChanged,
                onDisconnect: onDisconnect,
                onCollapseBar: onCollapseBar,
                barCollapsed: barCollapsed,
                onToggleLegacyToolbar: onToggleLegacyToolbar,
                legacyToolbarVisible: legacyToolbarVisible,
                sessionDuration: sessionDuration,
                rowHeight: rowHeight,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 桌面形态：画面 28% 暗罩 + 右上角滑出浮层（180ms ease-out + 淡入）。
class SessionControlCenterOverlay extends StatefulWidget {
  final FFI ffi;
  final String id;
  final VoidCallback onClose;
  final VoidCallback? onDisconnect;
  final ValueChanged<bool>? onCollapseBar;
  final bool barCollapsed;
  final VoidCallback? onToggleLegacyToolbar;
  final bool legacyToolbarVisible;
  final Duration Function()? sessionDuration;
  final SessionControlGroup initialGroup;
  final ValueChanged<SessionControlGroup>? onGroupChanged;
  /// 浮层顶部留出的顶栏高度（桌面 36，移动端 38/44）。
  final double topOffset;

  const SessionControlCenterOverlay({
    Key? key,
    required this.ffi,
    required this.id,
    required this.onClose,
    this.onDisconnect,
    this.onCollapseBar,
    this.barCollapsed = false,
    this.onToggleLegacyToolbar,
    this.legacyToolbarVisible = false,
    this.sessionDuration,
    this.initialGroup = SessionControlGroup.screen,
    this.onGroupChanged,
    this.topOffset = kSessionTopBarHeight,
  }) : super(key: key);

  @override
  State<SessionControlCenterOverlay> createState() =>
      _SessionControlCenterOverlayState();
}

class _SessionControlCenterOverlayState
    extends State<SessionControlCenterOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 180),
  );
  late final Animation<double> _curve =
      CurvedAnimation(parent: _controller, curve: Curves.easeOutCubic);
  late final Animation<Offset> _slide = Tween<Offset>(
    begin: const Offset(0.08, -0.02),
    end: Offset.zero,
  ).animate(_curve);

  @override
  void initState() {
    super.initState();
    _controller.forward();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        Positioned(
          left: 0,
          right: 0,
          top: widget.topOffset,
          bottom: 0,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onClose,
            child: const ColoredBox(color: Color(0x47000000)),
          ),
        ),
        Positioned(
          right: 10,
          top: widget.topOffset + 8,
          child: FadeTransition(
            opacity: _curve,
            child: SlideTransition(
              position: _slide,
              child: SessionControlCenterPanel(
                ffi: widget.ffi,
                id: widget.id,
                onClose: widget.onClose,
                onDisconnect: widget.onDisconnect,
                onCollapseBar: widget.onCollapseBar,
                barCollapsed: widget.barCollapsed,
                onToggleLegacyToolbar: widget.onToggleLegacyToolbar,
                legacyToolbarVisible: widget.legacyToolbarVisible,
                sessionDuration: widget.sessionDuration,
                initialGroup: widget.initialGroup,
                onGroupChanged: widget.onGroupChanged,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// 手机形态：底部升起的 sheet（高度 70%），分组导航为横向 chips。
class SessionControlCenterSheet extends StatelessWidget {
  final FFI ffi;
  final String id;
  final VoidCallback onClose;
  final VoidCallback? onDisconnect;
  final ValueChanged<bool>? onCollapseBar;
  final bool barCollapsed;
  final VoidCallback? onToggleLegacyToolbar;
  final bool legacyToolbarVisible;
  final Duration Function()? sessionDuration;
  final SessionControlGroup initialGroup;
  final ValueChanged<SessionControlGroup>? onGroupChanged;
  final double heightFactor;

  const SessionControlCenterSheet({
    Key? key,
    required this.ffi,
    required this.id,
    required this.onClose,
    this.onDisconnect,
    this.onCollapseBar,
    this.barCollapsed = false,
    this.onToggleLegacyToolbar,
    this.legacyToolbarVisible = false,
    this.sessionDuration,
    this.initialGroup = SessionControlGroup.screen,
    this.onGroupChanged,
    this.heightFactor = 0.7,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final alias = bind.mainGetPeerOptionSync(id: id, key: 'alias');
    final name = getDesktopTabLabel(id, alias);
    final elapsed =
        formatSessionElapsed(sessionDuration?.call() ?? Duration.zero);
    return Stack(
      children: [
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onClose,
            child: const ColoredBox(color: Color(0x66000000)),
          ),
        ),
        Align(
          alignment: Alignment.bottomCenter,
          child: FractionallySizedBox(
            heightFactor: heightFactor,
            widthFactor: 1,
            child: Container(
              decoration: const BoxDecoration(
                color: SessionColors.surface,
                borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
                border: Border(
                  top: BorderSide(color: Color(0x1FFFFFFF)),
                ),
              ),
              child: ClipRRect(
                borderRadius:
                    const BorderRadius.vertical(top: Radius.circular(16)),
                child: Column(
                  children: [
                    Container(
                      width: 36,
                      height: 4,
                      margin: const EdgeInsets.only(top: 8, bottom: 4),
                      decoration: BoxDecoration(
                        color: const Color(0x33FFFFFF),
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                    SizedBox(
                      height: 44,
                      child: Row(
                        children: [
                          const SizedBox(width: 16),
                          const Text('控制中心',
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                                color: SessionColors.text,
                              )),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text('$name · $elapsed',
                                style: const TextStyle(
                                    fontSize: 11,
                                    color: Color(0x6BFFFFFF)),
                                overflow: TextOverflow.ellipsis),
                          ),
                          IconButton(
                            icon: const Icon(Icons.close,
                                size: 18, color: SessionColors.textMuted),
                            onPressed: onClose,
                          ),
                        ],
                      ),
                    ),
                    const SessionDivider(indent: 0),
                    Expanded(
                      child: SessionControlCenterBody(
                        ffi: ffi,
                        id: id,
                        horizontalNav: true,
                        rowHeight: 44,
                        initialGroup: initialGroup,
                        onGroupChanged: onGroupChanged,
                        onDisconnect: onDisconnect,
                        onCollapseBar: onCollapseBar,
                        barCollapsed: barCollapsed,
                        onToggleLegacyToolbar: onToggleLegacyToolbar,
                        legacyToolbarVisible: legacyToolbarVisible,
                        sessionDuration: sessionDuration,
                      ),
                    ),
                    SizedBox(height: MediaQuery.of(context).padding.bottom),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// 会话控制中心入口：按屏幕尺寸在桌面浮层 / 手机 sheet / 平板浮层之间切换。
class SessionControlCenterResponsive extends StatelessWidget {
  final FFI ffi;
  final String id;
  final VoidCallback onClose;
  final VoidCallback? onDisconnect;
  final Duration Function()? sessionDuration;
  final ValueChanged<bool>? onCollapseBar;
  final bool barCollapsed;
  final VoidCallback? onToggleLegacyToolbar;
  final bool legacyToolbarVisible;
  final SessionControlGroup initialGroup;
  final ValueChanged<SessionControlGroup>? onGroupChanged;
  final double topOffset;

  const SessionControlCenterResponsive({
    Key? key,
    required this.ffi,
    required this.id,
    required this.onClose,
    this.onDisconnect,
    this.sessionDuration,
    this.onCollapseBar,
    this.barCollapsed = false,
    this.onToggleLegacyToolbar,
    this.legacyToolbarVisible = false,
    this.initialGroup = SessionControlGroup.screen,
    this.onGroupChanged,
    this.topOffset = kSessionTopBarHeight,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final isPhone = media.size.shortestSide < 600;
    if (isPhone) {
      return SessionControlCenterSheet(
        ffi: ffi,
        id: id,
        onClose: onClose,
        onDisconnect: onDisconnect,
        sessionDuration: sessionDuration,
        onCollapseBar: onCollapseBar,
        barCollapsed: barCollapsed,
        onToggleLegacyToolbar: onToggleLegacyToolbar,
        legacyToolbarVisible: legacyToolbarVisible,
        initialGroup: initialGroup,
        onGroupChanged: onGroupChanged,
      );
    }
    return SessionControlCenterOverlay(
      ffi: ffi,
      id: id,
      onClose: onClose,
      onDisconnect: onDisconnect,
      sessionDuration: sessionDuration,
      onCollapseBar: onCollapseBar,
      barCollapsed: barCollapsed,
      onToggleLegacyToolbar: onToggleLegacyToolbar,
      legacyToolbarVisible: legacyToolbarVisible,
      initialGroup: initialGroup,
      onGroupChanged: onGroupChanged,
      topOffset: topOffset,
    );
  }
}

/// 窗口置顶：桌面端由 window_manager 提供；子窗口不支持时保持关闭并可点。
class _AlwaysOnTopRow extends StatefulWidget {
  final double height;
  const _AlwaysOnTopRow({Key? key, required this.height}) : super(key: key);

  @override
  State<_AlwaysOnTopRow> createState() => _AlwaysOnTopRowState();
}

class _AlwaysOnTopRowState extends State<_AlwaysOnTopRow> {
  bool _value = false;

  @override
  void initState() {
    super.initState();
    _read();
  }

  Future<void> _read() async {
    try {
      final v = await windowManager.isAlwaysOnTop();
      if (mounted && v != _value) setState(() => _value = v);
    } catch (e) {
      debugPrint('read always-on-top failed: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    return SessionSwitchRow(
      label: '置顶',
      value: _value,
      height: widget.height,
      onChanged: (v) async {
        try {
          await windowManager.setAlwaysOnTop(v);
          if (mounted) setState(() => _value = v);
        } catch (e) {
          debugPrint('set always-on-top failed: $e');
        }
      },
    );
  }
}
