import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:taildesk/common.dart' hide Dialog;
import 'package:taildesk/common/taildesk_connect.dart';
import 'package:taildesk/consts.dart';
import 'package:taildesk/desktop/cloud/taildesk_cloud_api.dart';
import 'package:taildesk/desktop/pages/taildesk_home_page.dart';
import 'package:taildesk/desktop/ui/pages/remote/account_dialog.dart';
import 'package:taildesk/models/platform_model.dart';

import '../../tokens.dart';
import '../../widgets/common.dart';
import '../../widgets/inputs.dart';
import 'settings_lock.dart';

const double _kContentWidth = 760.0;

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

/// 连接：服务、中继设置、兼容模式、ABR、端口转发复用、局域网发现、直连 IP。
class ConnectionTab extends StatefulWidget {
  /// 与「安全与授权」tab 共享的锁状态，由 settings_page 持有。
  final ValueNotifier<bool> lock;

  const ConnectionTab({Key? key, required this.lock}) : super(key: key);

  @override
  State<ConnectionTab> createState() => _ConnectionTabState();
}

class _ConnectionTabState extends State<ConnectionTab> {
  RxBool? _serviceStop;
  bool _serviceBtnEnabled = true;

  @override
  void initState() {
    super.initState();
    if (!isWeb) {
      _serviceStop = Get.isRegistered<RxBool>(tag: 'stop-service')
          ? Get.find<RxBool>(tag: 'stop-service')
          : RxBool(false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: widget.lock,
      builder: (context, locked, _) {
        return _body([
          _serviceCard(),
          _networkCard(),
          _connectionCard(),
          _directAndLanCard(locked),
        ]);
      },
    );
  }

  // ---------------------------------------------------------------- 服务

  Widget _serviceCard() {
    // 旧页：`if (!isWeb) service()`，service() 内部对 outgoing-only 隐藏。
    if (isWeb || bind.isOutgoingOnly()) return const SizedBox.shrink();
    final serviceStop = _serviceStop;
    if (serviceStop == null) return const SizedBox.shrink();
    final hideStopService =
        bind.mainGetBuildinOption(key: kOptionHideStopService) == 'Y';
    return Obx(() {
      if (hideStopService && !serviceStop.value) return const SizedBox.shrink();
      final stopped = serviceStop.value;
      return TdCard(
        title: translate('Service'),
        child: Align(
          alignment: Alignment.centerLeft,
          child: TdButton(
            label: translate(stopped ? 'Start' : 'Stop'),
            variant: TdButtonVariant.secondary,
            onPressed: _serviceBtnEnabled
                ? () async {
                    setState(() => _serviceBtnEnabled = false);
                    await start_service(stopped);
                    // 旧逻辑：1 秒后重新启用按钮。
                    Future.delayed(const Duration(seconds: 1), () {
                      if (mounted) setState(() => _serviceBtnEnabled = true);
                    });
                  }
                : null,
          ),
        ),
      );
    });
  }

  // ------------------------------------------------------- 中继设置 / 兼容

  Widget _networkCard() {
    final compatEnabled = mainGetBoolOptionSync(kOptionTailDeskRustDeskCompat);
    final rows = <Widget>[
      _cloudRow(),
      SettingRow(
        label: translate('Relay settings'),
        control: Icon(Icons.chevron_right,
            size: 18, color: TdPalette.of(context).muted),
        onTap: () {
          _showRelaySettings(context);
        },
      ),
      _optSwitch(
        label: translate('Allow RustDesk compatible connections'),
        optionKey: kOptionTailDeskRustDeskCompat,
        enabled: !bind.isDisableSettings(),
        optSetter: (key, value) async {
          if (value && !await confirmTailDeskCompatEnable(context)) {
            return;
          }
          await mainSetBoolOption(key, value);
        },
        update: (_) => setState(() {}),
      ),
      if (compatEnabled)
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 14),
          child: InfoBanner(
            key: const ValueKey('taildesk-compat-warning-text'),
            text: translate(kTailDeskCompatEnableWarning),
            tone: TdTone.danger,
            icon: Icons.warning_amber_rounded,
          ),
        ),
    ];
    return TdCard(
      title: translate('Network'),
      padding: EdgeInsets.zero,
      child: _rows(rows),
    );
  }

  // ----------------------------------------------- 云端服务

  /// 显示 `taildesk-cloud-url` 与当前登录状态；「配置」打开账号对话框。
  Widget _cloudRow() {
    return AnimatedBuilder(
      animation: TailDeskCloudApi.instance,
      builder: (context, _) {
        final api = TailDeskCloudApi.instance;
        final url = api.baseUrlSync;
        final loggedIn = api.isLoggedIn;
        final user = api.usernameSync;
        final status = loggedIn
            ? (user.isEmpty ? '已登录' : '已登录 · $user')
            : '未登录';
        final description =
            url.isEmpty ? '未配置服务器地址 · $status' : '$url\n$status';
        return SettingRow(
          label: '云端服务',
          description: description,
          control: TdButton(
            label: '配置',
            variant: TdButtonVariant.secondary,
            onPressed: () => showAccountDialog(context),
          ),
        );
      },
    );
  }

  // ----------------------------------------------- ABR / 端口转发复用

  Widget _connectionCard() {
    final incomingOnly = bind.isIncomingOnly();
    final outgoingOnly = bind.isOutgoingOnly();
    final rows = <Widget>[
      if (!isWeb && !outgoingOnly)
        _optSwitch(
          label: translate('Adaptive bitrate'),
          optionKey: kOptionEnableAbr,
        ),
      if (!isWeb && !incomingOnly)
        _optSwitch(
          label: translate('Reuse one connection for port forwarding'),
          optionKey: kOptionEnablePortForwardMux,
          isServer: false,
          tooltip: translate('port-forward-mux-tip'),
        ),
    ];
    if (rows.isEmpty) return const SizedBox.shrink();
    return TdCard(
      title: translate('Connection'),
      padding: EdgeInsets.zero,
      child: _rows(rows),
    );
  }

  // ------------------------------------- 直连 / 局域网（受 PIN 解锁闸保护）

  /// 这三项原本在安全页的锁内，重构移到连接页后需要套同一把锁。
  Widget _directAndLanCard(bool locked) {
    final p = TdPalette.of(context);
    final directIpEnabled = option2bool(
        kOptionDirectServer, bind.mainGetOptionSync(key: kOptionDirectServer));
    final rows = <Widget>[
      _optSwitch(
        label: translate('Deny LAN discovery'),
        optionKey: 'enable-lan-discovery',
        reverse: true,
        enabled: !locked,
      ),
      _optSwitch(
        label: translate('Enable direct IP access'),
        optionKey: kOptionDirectServer,
        enabled: !locked,
        update: (_) => setState(() {}),
      ),
      if (directIpEnabled)
        _NumberApplyRow(
          label: translate('Port'),
          optionKey: kOptionDirectAccessPort,
          hint: '21118',
          enabled: !locked,
        ),
    ];
    return TdCard(
      title: translate('Direct IP Access'),
      padding: EdgeInsets.zero,
      child: Stack(
        children: [
          Opacity(
            opacity: locked ? 0.35 : 1.0,
            child: IgnorePointer(
              ignoring: locked,
              child: _rows(rows),
            ),
          ),
          if (locked)
            Positioned.fill(
              child: GestureDetector(
                onTap: () => unlockSettings(widget.lock),
                child: Container(
                  decoration: BoxDecoration(
                    color: p.surface.withOpacity(0.72),
                    borderRadius:
                        BorderRadius.circular(TdSpace.chipRadius),
                  ),
                  alignment: Alignment.center,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.security, size: 28, color: p.accentInk),
                      const SizedBox(height: 10),
                      TdButton(
                        label: translate('Unlock Security Settings'),
                        variant: TdButtonVariant.primary,
                        onPressed: () => unlockSettings(widget.lock),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------- 开关行

  /// 对应旧 `_OptionCheckBox`：同样的 getter/setter 分流、reverse、fakeValue
  /// 与 isOptionFixed 判定，只是外壳换成 TdSwitchRow。
  Widget _optSwitch({
    required String label,
    required String optionKey,
    bool isServer = true,
    bool reverse = false,
    bool enabled = true,
    bool? fakeValue,
    void Function(bool)? update,
    bool Function()? optGetter,
    Future<void> Function(String, bool)? optSetter,
    String? tooltip,
  }) {
    bool getOpt() => optGetter != null
        ? optGetter()
        : (isServer
            ? mainGetBoolOptionSync(optionKey)
            : mainGetLocalBoolOptionSync(optionKey));

    var value = getOpt();
    if (reverse) value = !value;
    if (fakeValue != null) {
      value = fakeValue;
      enabled = false;
    }

    final row = TdSwitchRow(
      label: label,
      value: value,
      enabled: enabled && !isOptionFixed(optionKey),
      onChanged: (v) async {
        var option = reverse ? !v : v;
        if (optSetter != null) {
          await optSetter(optionKey, option);
        } else if (isServer) {
          await mainSetBoolOption(optionKey, option);
        } else {
          await mainSetLocalBoolOption(optionKey, option);
        }
        final readOption = getOpt();
        if (mounted) setState(() {});
        update?.call(readOption);
      },
    );
    return tooltip == null ? row : Tooltip(message: tooltip, child: row);
  }
}

/// 数字输入 + 应用。对应旧页里"端口""超时分钟"那种
/// `TextField(95px) + ElevatedButton(Apply)` 的组合。
class _NumberApplyRow extends StatefulWidget {
  final String label;
  final String optionKey;
  final String hint;
  final bool enabled;

  const _NumberApplyRow({
    Key? key,
    required this.label,
    required this.optionKey,
    required this.hint,
    this.enabled = true,
  }) : super(key: key);

  @override
  State<_NumberApplyRow> createState() => _NumberApplyRowState();
}

class _NumberApplyRowState extends State<_NumberApplyRow> {
  late final TextEditingController _controller;
  bool _dirty = false;

  @override
  void initState() {
    super.initState();
    _controller =
        TextEditingController(text: bind.mainGetOptionSync(key: widget.optionKey));
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  bool get _valid {
    final v = int.tryParse(_controller.text);
    return v != null && v >= 0 && v <= 65535;
  }

  @override
  Widget build(BuildContext context) {
    final editable = widget.enabled && !isOptionFixed(widget.optionKey);
    return SettingRow(
      label: widget.label,
      enabled: editable,
      control: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IgnorePointer(
            ignoring: !editable,
            child: Opacity(
              opacity: editable ? 1.0 : 0.55,
              child: TdTextField(
                controller: _controller,
                hint: widget.hint,
                numeric: true,
                width: 110,
                onChanged: (_) {
                  setState(() => _dirty = true);
                },
              ),
            ),
          ),
          const SizedBox(width: TdSpace.gap),
          TdButton(
            label: translate('Apply'),
            variant: TdButtonVariant.secondary,
            onPressed: (_dirty && _valid && editable)
                ? () async {
                    await bind.mainSetOption(
                        key: widget.optionKey, value: _controller.text);
                    if (mounted) setState(() => _dirty = false);
                  }
                : null,
          ),
        ],
      ),
    );
  }
}

// ------------------------------------------------------------------ 中继设置弹窗

const String _kDefaultDerpMapUrl = 'https://tailcat.dev/derpmap.json';

BoxDecoration _dialogDecoration(TdPalette p) => BoxDecoration(
      color: p.surface,
      borderRadius: BorderRadius.circular(14),
      boxShadow: const [
        BoxShadow(
          color: Color(0x260F172A),
          blurRadius: 32,
          offset: Offset(0, 12),
        ),
        BoxShadow(
          color: Color(0x140F172A),
          blurRadius: 6,
          offset: Offset(0, 2),
        ),
      ],
    );

/// 与旧的 [showTailDeskRelaySettings] 相同的读取 / 保存流程，仅换新弹窗外观。
Future<void> _showRelaySettings(BuildContext context) async {
  if (bind.isDisableSettings()) return;
  final current = await bind.mainGetOption(key: 'tailcat-derp-map-url');
  if (!context.mounted) return;
  final hosting = await tailDeskRelayHosting();
  final value = await showDialog<String>(
    context: context,
    builder: (context) => _RelaySettingsDialog(
      initialUrl: current,
      hosting: hosting,
    ),
  );
  if (value == null || !context.mounted) return;
  try {
    await saveTailDeskDerpMapUrl(value);
  } on FormatException catch (error) {
    if (!context.mounted) return;
    await showDialog<void>(
      context: context,
      builder: (context) => _RelayMessageDialog(message: error.message),
    );
  }
}

class _RelaySettingsDialog extends StatefulWidget {
  final String initialUrl;
  final bool hosting;

  const _RelaySettingsDialog({
    super.key,
    required this.initialUrl,
    required this.hosting,
  });

  @override
  State<_RelaySettingsDialog> createState() => _RelaySettingsDialogState();
}

class _RelaySettingsDialogState extends State<_RelaySettingsDialog> {
  late final _url = TextEditingController(
      text: widget.initialUrl.isEmpty
          ? _kDefaultDerpMapUrl
          : widget.initialUrl);
  String? _error;

  @override
  void dispose() {
    _url.dispose();
    super.dispose();
  }

  void _save() {
    final value = _url.text.trim();
    final uri = Uri.tryParse(value);
    if (value.isNotEmpty &&
        (uri == null ||
            uri.scheme != 'https' ||
            uri.host.isEmpty ||
            uri.authority.contains('@') ||
            uri.hasFragment ||
            RegExp(r'\s').hasMatch(value))) {
      setState(() =>
          _error = translate('Enter an HTTPS URL without credentials or a fragment'));
      return;
    }
    Navigator.pop(context, value == _kDefaultDerpMapUrl ? '' : value);
  }

  @override
  Widget build(BuildContext context) {
    final p = TdPalette.of(context);
    return Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: Container(
          padding: const EdgeInsets.all(24),
          decoration: _dialogDecoration(p),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                translate('Relay settings'),
                style: TdFont.panelTitle.copyWith(color: p.text),
              ),
              const SizedBox(height: 16),
              TdTextField(
                key: const ValueKey('taildesk-derp-map-url'),
                controller: _url,
                label: translate('DERP map URL'),
                error: _error,
                keyboardType: TextInputType.url,
                autocorrect: false,
                enableSuggestions: false,
                onSubmitted: (_) => _save(),
              ),
              const SizedBox(height: 16),
              if (widget.hosting) ...[
                Text(
                  translate(
                      'Saving restarts sharing and disconnects current sessions.'),
                  style: TdFont.desc.copyWith(color: p.text2, height: 1.5),
                ),
                const SizedBox(height: 6),
              ],
              Text(
                translate(
                    'Applies after sharing restarts or a new tunnel opens. Embedded relay addresses keep their relay.'),
                style: TdFont.desc.copyWith(color: p.text2, height: 1.5),
              ),
              const SizedBox(height: 22),
              Row(
                children: [
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: _DialogTextAction(
                        label: translate('Reset to default'),
                        onPressed: () => setState(() {
                          _url.text = _kDefaultDerpMapUrl;
                          _error = null;
                        }),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  TdButton(
                    label: translate('Cancel'),
                    variant: TdButtonVariant.secondary,
                    height: 36,
                    onPressed: () => Navigator.pop(context),
                  ),
                  const SizedBox(width: 8),
                  TdButton(
                    label: translate('Save'),
                    variant: TdButtonVariant.primary,
                    height: 36,
                    onPressed: _save,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DialogTextAction extends StatelessWidget {
  final String label;
  final VoidCallback? onPressed;

  const _DialogTextAction({required this.label, this.onPressed});

  @override
  Widget build(BuildContext context) {
    final p = TdPalette.of(context);
    final enabled = onPressed != null;
    return InkWell(
      focusColor: Colors.transparent,
      onTap: onPressed,
      borderRadius: BorderRadius.circular(8),
      splashFactory: NoSplash.splashFactory,
      highlightColor: Colors.transparent,
      hoverColor: p.hover,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 9),
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TdFont.button.copyWith(
            color: enabled ? p.accentInk : p.disabled,
          ),
        ),
      ),
    );
  }
}

class _RelayMessageDialog extends StatelessWidget {
  final String message;

  const _RelayMessageDialog({required this.message});

  @override
  Widget build(BuildContext context) {
    final p = TdPalette.of(context);
    return Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Container(
          padding: const EdgeInsets.all(24),
          decoration: _dialogDecoration(p),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                message,
                style: TdFont.body.copyWith(color: p.text2, height: 1.5),
              ),
              const SizedBox(height: 20),
              Align(
                alignment: Alignment.centerRight,
                child: TdButton(
                  label: translate('OK'),
                  variant: TdButtonVariant.primary,
                  height: 36,
                  onPressed: () => Navigator.pop(context),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
