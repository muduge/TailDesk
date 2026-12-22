import 'dart:async';

import 'package:flutter/material.dart';

import '../common.dart';
import '../consts.dart';
import '../desktop/ui/tokens.dart';
import '../models/platform_model.dart';
import '../models/server_model.dart';

typedef TailDeskSetPassword = void Function({VoidCallback? notEmptyCallback});

/// Generates a new temporary password, then reloads the value shown in the UI.
/// The reload must not start until generation finishes, or it can read the old password.
Future<void> refreshTailDeskDisplayedPassword({
  required Future<void> Function() updateTemporary,
  required FutureOr<void> Function() updateModel,
}) async {
  await updateTemporary();
  await updateModel();
}

bool tailDeskShareSettingsAllowed() =>
    !bind.isDisableSettings() &&
    bind.mainGetBuildinOption(key: kOptionHideSecuritySetting) != 'Y';

class TailDeskShareSettings extends StatefulWidget {
  final TailDeskSetPassword openSetPassword;

  /// Android share screen owns the only password refresh control.
  final bool includePasswordRefresh;

  const TailDeskShareSettings({
    super.key,
    required this.openSetPassword,
    this.includePasswordRefresh = false,
  });

  @override
  State<TailDeskShareSettings> createState() => _TailDeskShareSettingsState();
}

class _TailDeskShareSettingsState extends State<TailDeskShareSettings> {
  @override
  void initState() {
    super.initState();
    gFFI.serverModel.addListener(_rebuild);
    gFFI.serverModel.updatePasswordModel();
  }

  @override
  void dispose() {
    gFFI.serverModel.removeListener(_rebuild);
    super.dispose();
  }

  void _rebuild() {
    if (mounted) setState(() {});
  }

  Future<void> _setOtpLength(String value) async {
    final model = gFFI.serverModel;
    if (value == model.temporaryPasswordLength) return;
    await model.setTemporaryPasswordLength(value);
    await bind.mainUpdateTemporaryPassword();
    await model.updatePasswordModel();
    showToast(translate('Successful'));
  }

  Future<void> _applyMethod(String value) async {
    await bind.mainSetOption(key: kOptionVerificationMethod, value: value);
    await gFFI.serverModel.updatePasswordModel();
  }

  Future<void> _onVerification(String value) async {
    if (value == kUsePermanentPassword &&
        (await bind.mainGetCommon(key: 'permanent-password-set')) != 'true') {
      if (isChangePermanentPasswordDisabled()) {
        await _applyMethod(value);
        return;
      }
      widget.openSetPassword(notEmptyCallback: () {
        _applyMethod(value);
      });
    } else {
      await _applyMethod(value);
    }
  }

  @override
  Widget build(BuildContext context) {
    final model = gFFI.serverModel;
    return TailDeskShareSettingsView(
      approveMode: model.approveMode,
      verificationMethod: model.verificationMethod,
      otpLength: model.temporaryPasswordLength,
      numeric: model.allowNumericOneTimePassword,
      approveFixed: isOptionFixed(kOptionApproveMode),
      numericFixed: isOptionFixed(kOptionAllowNumericOneTimePassword),
      permanentPasswordDisabled: isChangePermanentPasswordDisabled(),
      onApprove: (mode) async {
        await model.setApproveMode(mode);
        await model.updatePasswordModel();
      },
      onVerification: _onVerification,
      onSetPermanent: () => widget.openSetPassword(),
      onOtpLength: (value) {
        unawaited(_setOtpLength(value));
      },
      onToggleNumeric: () {
        model.switchAllowNumericOneTimePassword();
        model.updatePasswordModel();
      },
      passwordValue: model.serverPasswd.text,
      onRefreshPassword: widget.includePasswordRefresh
          ? () {
              unawaited(refreshTailDeskDisplayedPassword(
                updateTemporary: () => bind.mainUpdateTemporaryPassword(),
                updateModel: () async {
                  await model.updatePasswordModel();
                },
              ));
            }
          : null,
    );
  }
}

class TailDeskShareSettingsView extends StatelessWidget {
  final String approveMode;
  final String verificationMethod;
  final String otpLength;
  final bool numeric;
  final bool approveFixed;
  final bool numericFixed;
  final bool permanentPasswordDisabled;
  final Future<void> Function(String mode) onApprove;
  final Future<void> Function(String method) onVerification;
  final VoidCallback onSetPermanent;
  final ValueChanged<String> onOtpLength;
  final VoidCallback onToggleNumeric;
  final String passwordValue;
  final VoidCallback? onRefreshPassword;

  const TailDeskShareSettingsView({
    super.key,
    required this.approveMode,
    required this.verificationMethod,
    required this.otpLength,
    required this.numeric,
    required this.approveFixed,
    required this.numericFixed,
    required this.permanentPasswordDisabled,
    required this.onApprove,
    required this.onVerification,
    required this.onSetPermanent,
    required this.onOtpLength,
    required this.onToggleNumeric,
    this.passwordValue = '',
    this.onRefreshPassword,
  });

  bool get _showPassword => approveMode != 'click';

  String get _approveKey => approveMode == 'password' || approveMode == 'click'
      ? approveMode
      : 'both';

  @override
  Widget build(BuildContext context) {
    final p = TdPalette.of(context);
    final showPermanent = _showPassword &&
        verificationMethod != kUseTemporaryPassword &&
        !permanentPasswordDisabled;
    final showOneTime =
        _showPassword && verificationMethod != kUsePermanentPassword;
    final method = verificationMethod == kUseTemporaryPassword ||
            verificationMethod == kUsePermanentPassword ||
            verificationMethod == kUseBothPasswords
        ? verificationMethod
        : kUseBothPasswords;
    final passwordText =
        passwordValue.trim().isEmpty ? '-' : passwordValue.trim();
    final otpValue = otpLength == '8' || otpLength == '10' ? otpLength : '6';
    final fieldLabelStyle = isDesktop
        ? TdFont.label.copyWith(color: p.text)
        : TdFont.desc.copyWith(color: p.text2, fontWeight: FontWeight.w500);
    return Column(
      key: const ValueKey('taildesk-share-settings'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          translate('Security'),
          key: const ValueKey('taildesk-security-title'),
          style: TdFont.panelTitle.copyWith(color: p.text),
        ),
        const SizedBox(height: 12),
        Text(
          translate('Access method'),
          key: const ValueKey('taildesk-approve-label'),
          style: fieldLabelStyle,
        ),
        const SizedBox(height: 6),
        _menu(
          context,
          const ValueKey('taildesk-approve'),
          _approveKey,
          [
            _item('password', 'Password only',
                const ValueKey('taildesk-approve-password'), _approveKey, p),
            _item('click', 'Click only',
                const ValueKey('taildesk-approve-click'), _approveKey, p),
            _item('both', 'Password or click',
                const ValueKey('taildesk-approve-both'), _approveKey, p),
          ],
          approveFixed
              ? null
              : (value) {
                  if (value == null) return;
                  if (value == 'both') {
                    onApprove(defaultOptionApproveMode);
                  } else {
                    onApprove(value);
                  }
                },
        ),
        if (_showPassword) ...[
          const SizedBox(height: 12),
          Text(
            translate('Password type'),
            key: const ValueKey('taildesk-verify-label'),
            style: fieldLabelStyle,
          ),
          const SizedBox(height: 6),
          _menu(
            context,
            const ValueKey('taildesk-verify'),
            method,
            [
              _item(kUseTemporaryPassword, 'Use one-time password',
                  const ValueKey('taildesk-verify-temporary'), method, p),
              _item(kUsePermanentPassword, 'Use permanent password',
                  const ValueKey('taildesk-verify-permanent'), method, p),
              _item(kUseBothPasswords, 'Use both passwords',
                  const ValueKey('taildesk-verify-both'), method, p),
            ],
            (value) {
              if (value != null) onVerification(value);
            },
          ),
          if (showOneTime) ...[
            const SizedBox(height: 12),
            Text(
              translate('Password value'),
              key: const ValueKey('taildesk-password-value-label'),
              style: fieldLabelStyle,
            ),
            const SizedBox(height: 2),
            Row(
              key: const ValueKey('taildesk-password-value'),
              children: [
                Expanded(
                  child: Text(
                    passwordText,
                    style: TdFont.idNum.copyWith(color: p.text),
                  ),
                ),
                if (onRefreshPassword != null)
                  IconButton(
                    key: const ValueKey('taildesk-password-refresh'),
                    tooltip: translate('Refresh password'),
                    onPressed: onRefreshPassword,
                    iconSize: 17,
                    color: p.muted,
                    padding: EdgeInsets.zero,
                    constraints:
                        const BoxConstraints(minWidth: 32, minHeight: 32),
                    style: IconButton.styleFrom(
                      splashFactory: NoSplash.splashFactory,
                      highlightColor: Colors.transparent,
                      hoverColor: p.hover,
                    ),
                    icon: const Icon(Icons.refresh),
                  ),
              ],
            ),
          ],
        ],
        if (showPermanent || showOneTime) ...[
          const SizedBox(height: 4),
          if (showPermanent)
            ListTile(
              key: const ValueKey('taildesk-set-permanent'),
              dense: true,
              visualDensity: VisualDensity.compact,
              contentPadding: EdgeInsets.zero,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
              ),
              tileColor: Colors.transparent,
              hoverColor: p.hover,
              title: Text(
                translate('Set permanent password'),
                style: TdFont.label.copyWith(
                  fontFamily: isWindows ? 'Microsoft YaHei UI' : null,
                  color: p.text,
                ),
              ),
              trailing: Icon(
                Icons.chevron_right,
                size: 18,
                color: p.muted,
              ),
              onTap: onSetPermanent,
            ),
          if (showOneTime) ...[
            const SizedBox(height: 8),
            Text(
              translate('One-time password length'),
              key: const ValueKey('taildesk-otp-length-label'),
              style: fieldLabelStyle,
            ),
            const SizedBox(height: 6),
            _menu(
              context,
              const ValueKey('taildesk-otp-length'),
              otpValue,
              [
                _item('6', '6', const ValueKey('taildesk-otp-6'), otpValue, p),
                _item('8', '8', const ValueKey('taildesk-otp-8'), otpValue, p),
                _item(
                    '10', '10', const ValueKey('taildesk-otp-10'), otpValue, p),
              ],
              (value) {
                if (value != null) onOtpLength(value);
              },
            ),
          ],
          if (showOneTime) ...[
            const SizedBox(height: 4),
            SwitchListTile(
              key: const ValueKey('taildesk-otp-numeric'),
              dense: true,
              visualDensity: VisualDensity.compact,
              contentPadding: EdgeInsets.zero,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
              ),
              tileColor: Colors.transparent,
              hoverColor: p.hover,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              title: Text(
                translate('Numeric one-time password'),
                style: TdFont.label.copyWith(
                  fontFamily: isWindows ? 'Microsoft YaHei UI' : null,
                  color: p.text,
                ),
              ),
              value: numeric,
              onChanged: numericFixed ? null : (_) => onToggleNumeric(),
              thumbColor: WidgetStateProperty.resolveWith<Color?>(
                (states) => numericFixed ? p.disabled : Colors.white,
              ),
              trackColor: WidgetStateProperty.resolveWith<Color?>(
                (states) => states.contains(WidgetState.selected)
                    ? (numericFixed
                        ? p.primary.withOpacity(0.5)
                        : p.primary)
                    : p.subtle,
              ),
              trackOutlineColor: WidgetStateProperty.resolveWith<Color?>(
                (states) => states.contains(WidgetState.selected)
                    ? (numericFixed
                        ? p.primary.withOpacity(0.5)
                        : p.primary)
                    : p.line,
              ),
              overlayColor: WidgetStateProperty.all(Colors.transparent),
            ),
          ],
        ],
      ],
    );
  }

  DropdownMenuItem<String> _item(
      String value, String label, Key key, String selected, TdPalette p) {
    final isSelected = value == selected;
    return DropdownMenuItem<String>(
      key: key,
      value: value,
      child: Container(
        height: 36,
        alignment: Alignment.centerLeft,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: isSelected ? p.accentSoft : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Text(
          translate(label),
          maxLines: 2,
          softWrap: true,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontFamily: isWindows ? 'Microsoft YaHei UI' : null,
            fontSize: isDesktop ? TdFont.body.fontSize : 13,
            height: 1.15,
            fontWeight: isSelected ? FontWeight.w600 : FontWeight.w400,
            color: isSelected ? p.accentInk : p.text,
          ),
        ),
      ),
    );
  }

  String _itemLabel(DropdownMenuItem<String> item) {
    final child = item.child;
    if (child is Container) {
      final text = child.child;
      if (text is Text) return text.data ?? '';
    }
    return '';
  }

  Widget _menu(
    BuildContext context,
    Key key,
    String value,
    List<DropdownMenuItem<String>> items,
    ValueChanged<String?>? onChanged,
  ) {
    final p = TdPalette.of(context);
    final enabled = onChanged != null;
    final selectedStyle = TdFont.body.copyWith(
      fontFamily: isWindows ? 'Microsoft YaHei UI' : null,
      fontSize: isDesktop ? TdFont.body.fontSize : 13,
      height: 1.15,
      fontWeight: FontWeight.w500,
      color: enabled ? p.text : p.disabled,
    );
    return Theme(
      data: Theme.of(context).copyWith(
        hoverColor: p.hover,
        highlightColor: Colors.transparent,
        focusColor: Colors.transparent,
        splashColor: Colors.transparent,
        shadowColor: const Color(0x260F172A),
      ),
      child: Container(
        height: 40,
        padding: const EdgeInsets.only(left: 12, right: 8),
        decoration: BoxDecoration(
          color: enabled ? p.surface : p.subtle,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: p.line),
        ),
        child: DropdownButtonHideUnderline(
          child: DropdownButton<String>(
            key: key,
            isExpanded: true,
            value: value,
            items: items,
            onChanged: onChanged,
            elevation: 6,
            icon: Icon(
              Icons.keyboard_arrow_down,
              size: 17,
              color: enabled ? p.muted : p.disabled,
            ),
            iconSize: 17,
            dropdownColor: p.surface,
            borderRadius: BorderRadius.circular(TdSpace.chipRadius),
            menuMaxHeight: 280,
            focusColor: Colors.transparent,
            style: selectedStyle,
            selectedItemBuilder: (context) => [
              for (final item in items)
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    _itemLabel(item),
                    maxLines: 2,
                    softWrap: true,
                    overflow: TextOverflow.ellipsis,
                    style: selectedStyle,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
