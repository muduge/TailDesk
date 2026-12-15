import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:taildesk/common.dart';
import 'package:taildesk/common/widgets/dialog.dart';
import 'package:taildesk/consts.dart';
import 'package:taildesk/models/platform_model.dart';
import 'package:taildesk/models/server_model.dart';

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

/// 安全与授权：PIN 解锁闸、访问模式 + 授权项、2FA/可信设备、IP/ID 白名单、
/// 自动断开、RDP 共享、被控窗口。
class SecurityTab extends StatefulWidget {
  /// 与「连接」tab 共享的锁状态，由 settings_page 持有。
  final ValueNotifier<bool> lock;

  const SecurityTab({Key? key, required this.lock}) : super(key: key);

  @override
  State<SecurityTab> createState() => _SecurityTabState();
}

class _SecurityTabState extends State<SecurityTab> {
  /// 安装态默认锁住整页（和旧 `_SafetyState.locked = bind.mainIsInstalled()` 一致）。
  bool get _locked => widget.lock.value;

  void _refresh() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: widget.lock,
      builder: (context, locked, _) {
        if (locked) return _lockSection();
        // 旧页把整片内容包在 preventMouseKeyBuilder(block: locked) 里，
        // 这里保留同样的守卫组合。
        return preventMouseKeyBuilder(block: locked, child: _contentBody());
      },
    );
  }

  Widget _contentBody() {
    return _body([
      _permissionsCard(),
      _tfaCard(),
      _securityCard(),
    ]);
  }

  // ------------------------------------------------------------ PIN 解锁闸

  Widget _lockSection() {
    final p = TdPalette.of(context);
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(
          TdSpace.page, 24, TdSpace.page, 24),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: _kContentWidth),
          child: TdCard(
            flat: false,
            padding: const EdgeInsets.all(28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.security, size: 34, color: p.accentInk),
                const SizedBox(height: 14),
                TdButton(
                  label: translate('Unlock Security Settings'),
                  variant: TdButtonVariant.primary,
                  onPressed: _tryUnlock,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 解锁流程原样复用（校验逻辑在 settings_lock.dart，行为与旧页一致）。
  Future<void> _tryUnlock() => unlockSettings(widget.lock);

  // ------------------------------------------------------ 访问模式 + 授权

  Widget _permissionsCard() {
    final enabled = !_locked;
    final accessMode = bind.mainGetOptionSync(key: kOptionAccessMode);
    final mode = accessMode == 'full'
        ? 'full'
        : (accessMode == 'view' ? 'view' : defaultOptionAccessMode);
    // fakeValue：full/view 时授权项只是展示联动结果，不可单独改（照搬旧逻辑）。
    bool? fakeValue;
    if (mode == 'full') fakeValue = true;
    if (mode == 'view') fakeValue = false;

    final privacyImplsSupported = bind.mainSupportedPrivacyModeImpls() != '[]';

    final rows = <Widget>[
      _optSwitch(
        label: translate('Enable keyboard/mouse'),
        optionKey: kOptionEnableKeyboard,
        enabled: enabled,
        fakeValue: fakeValue,
      ),
      if (isWindows)
        _optSwitch(
          label: translate('Enable remote printer'),
          optionKey: kOptionEnableRemotePrinter,
          enabled: enabled,
          fakeValue: fakeValue,
        ),
      _optSwitch(
        label: translate('Enable clipboard'),
        optionKey: kOptionEnableClipboard,
        enabled: enabled,
        fakeValue: fakeValue,
      ),
      _optSwitch(
        label: translate('Enable file transfer'),
        optionKey: kOptionEnableFileTransfer,
        enabled: enabled,
        fakeValue: fakeValue,
      ),
      _optSwitch(
        label: translate('Enable audio'),
        optionKey: kOptionEnableAudio,
        enabled: enabled,
        fakeValue: fakeValue,
      ),
      _optSwitch(
        label: translate('Enable camera'),
        optionKey: kOptionEnableCamera,
        enabled: enabled,
        fakeValue: fakeValue,
      ),
      _optSwitch(
        label: translate('Enable terminal'),
        optionKey: kOptionEnableTerminal,
        enabled: enabled,
        fakeValue: fakeValue,
      ),
      _optSwitch(
        label: translate('Enable TCP tunneling'),
        optionKey: kOptionEnableTunnel,
        enabled: enabled,
        fakeValue: fakeValue,
      ),
      _optSwitch(
        label: translate('Enable remote restart'),
        optionKey: kOptionEnableRemoteRestart,
        enabled: enabled,
        fakeValue: fakeValue,
      ),
      _optSwitch(
        label: translate('Enable recording session'),
        optionKey: kOptionEnableRecordSession,
        enabled: enabled,
        fakeValue: fakeValue,
      ),
      if (isWindows)
        _optSwitch(
          label: translate('Enable blocking user input'),
          optionKey: kOptionEnableBlockInput,
          enabled: enabled,
          fakeValue: fakeValue,
        ),
      if (privacyImplsSupported)
        _optSwitch(
          label: translate('Enable privacy mode'),
          optionKey: kOptionEnablePrivacyMode,
          enabled: enabled,
          fakeValue: fakeValue,
        ),
      _optSwitch(
        label: translate('Enable remote configuration modification'),
        optionKey: kOptionAllowRemoteConfigModification,
        enabled: enabled,
        fakeValue: fakeValue,
      ),
    ];

    return TdCard(
      title: translate('Permissions'),
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 14),
            child: Align(
              alignment: Alignment.centerLeft,
              child: TdSegmented<String>(
                options: [
                  (defaultOptionAccessMode, translate('Custom')),
                  ('full', translate('Full Access')),
                  ('view', translate('Screen Share')),
                ],
                value: mode,
                enabled: enabled && !isOptionFixed(kOptionAccessMode),
                onChanged: (value) async {
                  await bind.mainSetOption(key: kOptionAccessMode, value: value);
                  _refresh();
                },
              ),
            ),
          ),
          const TdDivider(),
          _rows(rows),
        ],
      ),
    );
  }

  // ------------------------------------------------------------ 2FA / 可信

  Widget _tfaCard() {
    final enabled = !_locked;
    final has2fa = bind.mainHasValid2FaSync();
    final rows = <Widget>[
      TdSwitchRow(
        label: translate('enable-2fa-title'),
        value: has2fa,
        enabled: enabled,
        onChanged: (checked) async {
          if (!checked) {
            CommonConfirmDialog(
                gFFI.dialogManager, translate('cancel-2fa-confirm-tip'), () {
              change2fa(callback: _refresh);
            });
          } else {
            change2fa(callback: _refresh);
          }
        },
      ),
      if (has2fa)
        _optSwitch(
          label: translate('Enable trusted devices'),
          optionKey: kOptionEnableTrustedDevices,
          enabled: enabled,
          tooltip: translate('enable-trusted-devices-tip'),
          update: (_) {
            _refresh();
          },
        ),
      if (has2fa && mainGetBoolOptionSync(kOptionEnableTrustedDevices))
        SettingRow(
          label: translate('Manage trusted devices'),
          control: TdButton(
            label: translate('Manage trusted devices'),
            variant: TdButtonVariant.ghost,
            onPressed: enabled
                ? () {
                    manageTrustedDeviceDialog();
                  }
                : null,
          ),
        ),
    ];
    return TdCard(
      title: translate('2FA'),
      padding: EdgeInsets.zero,
      child: _rows(rows),
    );
  }

  // ---------------------------------------------------------------- 安全项

  Widget _securityCard() {
    final enabled = !_locked;
    final installed = bind.mainIsInstalled();
    final autoDisconnect = option2bool(kOptionAllowAutoDisconnect,
        bind.mainGetOptionSync(key: kOptionAllowAutoDisconnect));
    final unlockPin = bind.mainGetUnlockPin();

    final rows = <Widget>[
      if (isWindows && installed)
        TdSwitchRow(
          label: translate('Enable RDP session sharing'),
          value: bind.mainIsShareRdp(),
          enabled: enabled,
          onChanged: (value) async {
            await bind.mainSetShareRdp(enable: value);
            _refresh();
          },
        ),
      TdSwitchRow(
        label: translate('Use IP Whitelisting'),
        description:
            whitelistNotEmpty() ? translate('whitelist_tip') : null,
        value: whitelistNotEmpty(),
        enabled: enabled && !isOptionFixed(kOptionWhitelist),
        onChanged: (_) async {
          changeWhiteList(callback: _refresh);
        },
      ),
      TdSwitchRow(
        label: translate('Use ID whitelisting'),
        description:
            idWhitelistNotEmpty() ? translate('id_whitelist_tip') : null,
        value: idWhitelistNotEmpty(),
        enabled: enabled && !isOptionFixed(kOptionIdWhitelist),
        onChanged: (_) async {
          changeIdWhiteList(callback: _refresh);
        },
      ),
      _optSwitch(
        label: translate('auto_disconnect_option_tip'),
        optionKey: kOptionAllowAutoDisconnect,
        enabled: enabled,
        update: (_) => setState(() {}),
      ),
      if (autoDisconnect)
        _NumberApplyRow(
          label: translate('Timeout in minutes'),
          optionKey: kOptionAutoDisconnectTimeout,
          hint: '10',
          enabled: enabled,
        ),
      _optSwitch(
        label: translate('keep-awake-during-incoming-sessions-label'),
        optionKey: kOptionKeepAwakeDuringIncomingSessions,
        enabled: enabled,
      ),
      if (installed)
        _optSwitch(
          label: translate('allow-only-conn-window-open-tip'),
          optionKey: 'allow-only-conn-window-open',
          enabled: enabled,
        ),
      if (installed) _hideCmRow(enabled),
      if (installed && !isUnlockPinDisabled())
        TdSwitchRow(
          label: translate('Unlock with PIN'),
          value: unlockPin.isNotEmpty,
          enabled: enabled && !isOptionFixed(kOptionWhitelist),
          onChanged: (_) async {
            changeUnlockPinDialog(unlockPin, _refresh);
          },
        ),
    ];

    if (rows.isEmpty) return const SizedBox.shrink();
    return TdCard(
      title: translate('Security'),
      padding: EdgeInsets.zero,
      child: _rows(rows),
    );
  }

  /// 旧页里的 `hide_cm()`：只有在"固定密码 + 密码校验"下才有意义。
  Widget _hideCmRow(bool enabled) {
    return ChangeNotifierProvider<ServerModel>.value(
      value: gFFI.serverModel,
      child: Consumer<ServerModel>(builder: (context, model, child) {
        final enableHideCm = model.approveMode == 'password' &&
            model.verificationMethod == kUsePermanentPassword;
        final row = TdSwitchRow(
          label: translate('Hide connection management window'),
          value: model.hideCm,
          enabled: enabled && enableHideCm,
          onChanged: (value) {
            bind.mainSetOption(
                key: 'allow-hide-cm', value: bool2option('allow-hide-cm', value));
          },
        );
        return Tooltip(
            message: enableHideCm ? '' : translate('hide_cm_tip'), child: row);
      }),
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
    _controller = TextEditingController(
        text: bind.mainGetOptionSync(key: widget.optionKey));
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
