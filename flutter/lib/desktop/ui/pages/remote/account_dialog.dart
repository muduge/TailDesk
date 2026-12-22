import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:taildesk/desktop/cloud/taildesk_cloud_api.dart';
import 'package:taildesk/desktop/ui/tokens.dart';
import 'package:taildesk/desktop/ui/widgets/common.dart';
import 'package:taildesk/desktop/ui/widgets/inputs.dart';

/// 打开「云端账号」对话框（登录 / 注册 / 退出）。
///
/// 登录态变化通过 [TailDeskCloudApi] 的 ChangeNotifier 通知，调用方不需要
/// 处理返回值；`await showAccountDialog(context)` 返回后重新读取即可。
Future<void> showAccountDialog(BuildContext context) {
  return showDialog<void>(
    context: context,
    barrierDismissible: true,
    builder: (_) => const AccountDialog(),
  );
}

class AccountDialog extends StatefulWidget {
  const AccountDialog({Key? key}) : super(key: key);

  @override
  State<AccountDialog> createState() => _AccountDialogState();
}

class _AccountDialogState extends State<AccountDialog> {
  final _serverCtrl = TextEditingController();
  final _userCtrl = TextEditingController();
  final _passCtrl = TextEditingController();
  final _totpCtrl = TextEditingController();
  final _setupCodeCtrl = TextEditingController();
  final _disableCodeCtrl = TextEditingController();

  /// false = 登录，true = 注册。
  bool _register = false;
  bool _busy = false;
  String _error = '';
  String _status = '';

  /// 登录时的双因素验证码步骤：密码正确但账号启用了 TOTP 后置为 true。
  bool _loginTotpRequired = false;

  /// 已登录后的 TOTP 管理状态。
  bool _meLoading = false;
  bool _totpLoaded = false;
  bool _totpEnabled = false;
  bool _totpBusy = false;
  bool _disabling = false;
  String _totpError = '';
  String _totpStatus = '';
  TotpSetup? _setup;

  TailDeskCloudApi get _api => TailDeskCloudApi.instance;

  @override
  void initState() {
    super.initState();
    _api.addListener(_onAuthChanged);
    _prefill();
    if (_api.isLoggedIn) {
      _loadMe();
    }
  }

  Future<void> _prefill() async {
    final url = await _api.baseUrl;
    final user = _api.isLoggedIn ? await _api.username : null;
    if (!mounted) return;
    if (_serverCtrl.text.trim().isEmpty && url.isNotEmpty) {
      _serverCtrl.text = url;
    }
    if (_userCtrl.text.trim().isEmpty && user != null && user.isNotEmpty) {
      _userCtrl.text = user;
    }
  }

  @override
  void dispose() {
    _api.removeListener(_onAuthChanged);
    _serverCtrl.dispose();
    _userCtrl.dispose();
    _passCtrl.dispose();
    _totpCtrl.dispose();
    _setupCodeCtrl.dispose();
    _disableCodeCtrl.dispose();
    super.dispose();
  }

  /// 登录 / 退出时同步双因素状态：登录后拉取是否已开启，退出后清掉残留。
  void _onAuthChanged() {
    if (!mounted) return;
    if (_api.isLoggedIn) {
      if (!_totpLoaded && !_meLoading) _loadMe();
      return;
    }
    setState(() {
      _meLoading = false;
      _totpLoaded = false;
      _totpEnabled = false;
      _totpBusy = false;
      _disabling = false;
      _setup = null;
      _totpError = '';
      _totpStatus = '';
      _loginTotpRequired = false;
      _totpCtrl.clear();
    });
  }

  // ------------------------------------------------------------ 动作

  /// 只保留数字并截断到 6 位（TOTP 验证码）。
  void _keepSixDigits(TextEditingController controller, String value) {
    final digits = value.replaceAll(RegExp(r'\D'), '');
    final clipped = digits.length > 6 ? digits.substring(0, 6) : digits;
    if (clipped == value) return;
    controller.value = TextEditingValue(
      text: clipped,
      selection: TextSelection.collapsed(offset: clipped.length),
    );
  }

  String? _validateCode(String code) {
    if (code.isEmpty) return '请输入 6 位验证码';
    if (!RegExp(r'^\d{6}$').hasMatch(code)) return '验证码为 6 位数字';
    return null;
  }

  Future<void> _submit() async {
    if (_busy) return;
    FocusScope.of(context).unfocus();

    var server = _serverCtrl.text.trim();
    final username = _userCtrl.text.trim();
    final password = _passCtrl.text;
    final code = _totpCtrl.text.trim();
    String? error;

    if (server.isEmpty) {
      error = '请填写服务器地址';
    } else if (server.contains('://')) {
      if (!server.startsWith('http://') && !server.startsWith('https://')) {
        error = '服务器地址需以 http:// 或 https:// 开头';
      }
    } else {
      // 用户只填了域名时补全协议。
      server = 'https://$server';
    }
    if (error == null && username.isEmpty) {
      error = '请填写用户名';
    }
    if (error == null && _register) {
      if (username.length < 3 || username.length > 32) {
        error = '用户名需为 3–32 位';
      } else if (!RegExp(r'^[A-Za-z0-9_.-]+$').hasMatch(username)) {
        error = '用户名只能包含字母、数字和 . _ -';
      }
    }
    if (error == null && password.isEmpty) {
      error = '请填写密码';
    }
    if (error == null && _register && password.length < 8) {
      error = '密码至少 8 位';
    }
    if (error == null && !_register && _loginTotpRequired) {
      error = _validateCode(code);
    }
    if (error != null) {
      setState(() {
        _error = error!;
        _status = '';
      });
      return;
    }

    setState(() {
      _busy = true;
      _error = '';
      _status = '正在连接云端服务…';
    });

    try {
      await _api.setBaseUrl(server);
      if (_register) {
        await _api.register(username, password);
        if (!mounted) return;
        setState(() {
          _register = false;
          _status = '注册成功，正在登录…';
        });
      }
      await _api.login(
        username,
        password,
        totp: (!_register && _loginTotpRequired) ? code : null,
      );
      if (!mounted) return;
      Navigator.of(context).pop();
    } on TailDeskCloudException catch (e) {
      if (!mounted) return;
      final needsTotp = !_register && e.totpRequired == true;
      final invalidCode = e.message.toLowerCase().contains('invalid');
      setState(() {
        _busy = false;
        _status = '';
        if (needsTotp) {
          // 账号启用了 TOTP（或验证码错误）：显示验证码输入并清空旧值。
          _loginTotpRequired = true;
          _totpCtrl.clear();
          _error = invalidCode ? '验证码不正确，请重试' : '';
        } else {
          _error = e.message;
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = '操作失败：$e';
        _status = '';
      });
    }
  }

  Future<void> _logout() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      await _api.logout();
      if (!mounted) return;
      Navigator.of(context).pop();
    } on TailDeskCloudException catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = e.message;
      });
    }
  }

  // ------------------------------------------------------------ 视图

  @override
  Widget build(BuildContext context) {
    final p = TdPalette.of(context);
    return Dialog(
      backgroundColor: p.surface,
      elevation: 12,
      shadowColor: const Color(0x240F172A),
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: p.line),
      ),
      clipBehavior: Clip.antiAlias,
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 20, 24, 22),
            child: AnimatedBuilder(
              animation: _api,
              builder: (context, _) => Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _dialogHeader(p),
                  const SizedBox(height: 18),
                  if (_api.isLoggedIn) _loggedInView(p) else _formView(p),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _dialogHeader(TdPalette p) {
    final loggedIn = _api.isLoggedIn;
    final title = loggedIn ? '云端账号' : (_register ? '注册账号' : '登录账号');
    final String subtitle;
    if (loggedIn) {
      subtitle = '地址簿与设备同步到该账号';
    } else if (_register) {
      subtitle = '创建账号，在多台设备间同步地址簿';
    } else if (_loginTotpRequired) {
      subtitle = '请输入认证器中的 6 位验证码';
    } else {
      subtitle = '登录后可同步云端地址簿与设备';
    }
    return Row(
      children: [
        Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: p.subtle,
            borderRadius: BorderRadius.circular(11),
          ),
          alignment: Alignment.center,
          child: Icon(
            loggedIn ? Icons.cloud_done_outlined : Icons.cloud_outlined,
            size: 20,
            color: p.text,
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TdFont.panelTitle.copyWith(
                  color: p.text,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 2),
              Text(subtitle, style: TdFont.small.copyWith(color: p.text2)),
            ],
          ),
        ),
        InkWell(
          focusColor: Colors.transparent,
          borderRadius: BorderRadius.circular(8),
          onTap: () => Navigator.of(context).maybePop(),
          splashFactory: NoSplash.splashFactory,
          highlightColor: Colors.transparent,
          hoverColor: p.hover,
          child: Padding(
            padding: const EdgeInsets.all(6),
            child: Icon(Icons.close, size: 18, color: p.muted),
          ),
        ),
      ],
    );
  }

  Widget _formView(TdPalette p) {
    final register = _register;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TdSegmented<bool>(
          options: const [(false, '登录'), (true, '注册')],
          value: _register,
          enabled: !_busy,
          expand: true,
          onChanged: (v) => setState(() {
            _register = v;
            _error = '';
            _status = '';
            _loginTotpRequired = false;
            _totpCtrl.clear();
          }),
        ),
        const SizedBox(height: 16),
        TdTextField(
          controller: _serverCtrl,
          label: '服务器地址',
          hint: 'https://taildesk.muduge.cc.cd',
        ),
        const SizedBox(height: 12),
        TdTextField(
          controller: _userCtrl,
          label: '用户名',
          hint: register ? '3–32 位字母、数字或 . _ -' : '请输入用户名',
        ),
        const SizedBox(height: 12),
        TdTextField(
          controller: _passCtrl,
          label: '密码',
          hint: register ? '至少 8 位' : '请输入密码',
          obscure: true,
          onSubmitted: register || _loginTotpRequired ? null : (_) => _submit(),
        ),
        if (_loginTotpRequired && !register) ...[
          const SizedBox(height: 12),
          TdTextField(
            controller: _totpCtrl,
            label: '验证码',
            hint: '认证器中的 6 位数字',
            numeric: true,
            onChanged: (v) => _keepSixDigits(_totpCtrl, v),
            onSubmitted: (_) => _submit(),
          ),
        ],
        const SizedBox(height: 18),
        TdButton(
          label: register ? '注册' : '登录',
          expand: true,
          onPressed: _busy ? null : _submit,
        ),
        const SizedBox(height: 10),
        _statusLine(p),
      ],
    );
  }

  Widget _statusLine(TdPalette p) {
    if (_busy) {
      return Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          SizedBox(
            width: 12,
            height: 12,
            child: CircularProgressIndicator(strokeWidth: 1.6, color: p.muted),
          ),
          const SizedBox(width: 8),
          Text(
            _status.isEmpty ? '请稍候…' : _status,
            style: TdFont.small.copyWith(color: p.muted),
          ),
        ],
      );
    }
    if (_error.isNotEmpty) {
      return Text(
        _error,
        textAlign: TextAlign.center,
        style: TdFont.small.copyWith(color: p.danger),
      );
    }
    return Text(
      _register
          ? '用户名 3–32 位（字母、数字、. _ -），密码至少 8 位。'
          : (_loginTotpRequired
              ? '验证码每 30 秒刷新一次，可在认证器应用中查看。'
              : '登录凭据只保存在本机。'),
      textAlign: TextAlign.center,
      style: TdFont.small.copyWith(color: p.muted),
    );
  }

  // ------------------------------------------------------------ TOTP 管理

  Future<void> _loadMe() async {
    if (_meLoading) return;
    setState(() {
      _meLoading = true;
      _totpError = '';
    });
    try {
      final info = await _api.meInfo();
      if (!mounted) return;
      setState(() {
        _meLoading = false;
        _totpLoaded = true;
        _totpEnabled = info.totpEnabled;
      });
    } on TailDeskCloudException catch (e) {
      if (!mounted) return;
      setState(() {
        _meLoading = false;
        _totpLoaded = false;
        _totpError = _api.isLoggedIn ? e.message : '';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _meLoading = false;
        _totpLoaded = false;
        _totpError = '读取双因素状态失败：$e';
      });
    }
  }

  Future<void> _startSetup() async {
    if (_totpBusy) return;
    setState(() {
      _totpBusy = true;
      _totpError = '';
      _totpStatus = '';
      _disabling = false;
      _disableCodeCtrl.clear();
    });
    try {
      final setup = await _api.totpSetup();
      if (!mounted) return;
      setState(() {
        _totpBusy = false;
        _setup = setup;
        _setupCodeCtrl.clear();
      });
    } on TailDeskCloudException catch (e) {
      if (!mounted) return;
      final already = e.message.toLowerCase().contains('already enabled');
      setState(() {
        _totpBusy = false;
        _totpError = already ? '双因素认证已经开启' : e.message;
        if (already) _totpEnabled = true;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _totpBusy = false;
        _totpError = '获取绑定信息失败：$e';
      });
    }
  }

  void _cancelSetup() {
    _setupCodeCtrl.clear();
    setState(() {
      _setup = null;
      _totpError = '';
    });
  }

  Future<void> _enableTotp() async {
    final code = _setupCodeCtrl.text.trim();
    final error = _validateCode(code);
    if (error != null) {
      setState(() => _totpError = error);
      return;
    }
    if (_totpBusy) return;
    setState(() {
      _totpBusy = true;
      _totpError = '';
      _totpStatus = '';
    });
    try {
      await _api.totpEnable(code);
      if (!mounted) return;
      _setupCodeCtrl.clear();
      setState(() {
        _totpBusy = false;
        _setup = null;
        _totpEnabled = true;
        _totpStatus = '双因素认证已开启';
      });
    } on TailDeskCloudException catch (e) {
      if (!mounted) return;
      setState(() {
        _totpBusy = false;
        _totpError = e.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _totpBusy = false;
        _totpError = '启用失败：$e';
      });
    }
  }

  void _startDisable() {
    if (_totpBusy) return;
    _disableCodeCtrl.clear();
    _setupCodeCtrl.clear();
    setState(() {
      _disabling = true;
      _setup = null;
      _totpError = '';
      _totpStatus = '';
    });
  }

  void _cancelDisable() {
    _disableCodeCtrl.clear();
    setState(() {
      _disabling = false;
      _totpError = '';
    });
  }

  Future<void> _disableTotp() async {
    final code = _disableCodeCtrl.text.trim();
    final error = _validateCode(code);
    if (error != null) {
      setState(() => _totpError = error);
      return;
    }
    if (_totpBusy) return;
    setState(() {
      _totpBusy = true;
      _totpError = '';
      _totpStatus = '';
    });
    try {
      await _api.totpDisable(code);
      if (!mounted) return;
      _disableCodeCtrl.clear();
      setState(() {
        _totpBusy = false;
        _disabling = false;
        _totpEnabled = false;
        _totpStatus = '双因素认证已关闭';
      });
    } on TailDeskCloudException catch (e) {
      if (!mounted) return;
      setState(() {
        _totpBusy = false;
        _totpError = e.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _totpBusy = false;
        _totpError = '关闭失败：$e';
      });
    }
  }

  Future<void> _copySecret(String secret) async {
    if (secret.isEmpty) return;
    try {
      await Clipboard.setData(ClipboardData(text: secret));
      if (!mounted) return;
      setState(() {
        _totpStatus = '密钥已复制';
        _totpError = '';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _totpError = '复制失败：$e');
    }
  }

  Widget _totpSection(TdPalette p) {
    final Widget body;
    if (_meLoading && !_totpLoaded) {
      body = Row(
        children: [
          SizedBox(
            width: 12,
            height: 12,
            child: CircularProgressIndicator(strokeWidth: 1.6, color: p.muted),
          ),
          const SizedBox(width: 8),
          Text(
            '正在读取双因素状态…',
            style: TdFont.small.copyWith(color: p.muted),
          ),
        ],
      );
    } else if (!_totpLoaded) {
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            _totpError.isEmpty ? '无法读取双因素状态' : _totpError,
            style: TdFont.small.copyWith(color: p.danger),
          ),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: TdButton(
              label: '重试',
              variant: TdButtonVariant.ghost,
              height: 32,
              onPressed: _meLoading ? null : _loadMe,
            ),
          ),
        ],
      );
    } else if (_setup != null) {
      body = _setupView(p, _setup!);
    } else if (_disabling) {
      body = _disableView(p);
    } else {
      body = Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _totpEnabled ? '已开启' : '未开启',
                  style: TdFont.label.copyWith(
                    color: _totpEnabled ? p.successText : p.text2,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  _totpEnabled
                      ? '登录时需要输入认证器中的 6 位验证码。'
                      : '开启后登录需要认证器生成的 6 位验证码。',
                  style: TdFont.small.copyWith(color: p.muted),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          TdButton(
            label: _totpEnabled ? '关闭' : '设置',
            variant: _totpEnabled
                ? TdButtonVariant.dangerOutline
                : TdButtonVariant.secondary,
            height: 32,
            onPressed: _totpBusy
                ? null
                : (_totpEnabled ? _startDisable : _startSetup),
          ),
        ],
      );
    }
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: p.subtle,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: p.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '双因素认证',
            style: TdFont.label.copyWith(
              color: p.text,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          body,
          if (_totpStatus.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              _totpStatus,
              style: TdFont.small.copyWith(color: p.successText),
            ),
          ] else if (_totpError.isNotEmpty && _totpLoaded) ...[
            const SizedBox(height: 8),
            Text(
              _totpError,
              style: TdFont.small.copyWith(color: p.danger),
            ),
          ],
        ],
      ),
    );
  }

  Widget _setupView(TdPalette p, TotpSetup setup) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          '用认证器 App 扫描二维码，或手动输入下面的密钥，然后填 6 位验证码启用。',
          style: TdFont.small.copyWith(color: p.text2),
        ),
        const SizedBox(height: 10),
        Center(
          child: Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: p.line),
            ),
            child: setup.uri.isEmpty
                ? Padding(
                    padding: const EdgeInsets.all(12),
                    child: Text(
                      '二维码不可用，请手动输入密钥。',
                      style: TdFont.small.copyWith(color: p.text2),
                    ),
                  )
                : QrImageView(
                    data: setup.uri,
                    version: QrVersions.auto,
                    size: 160,
                    backgroundColor: Colors.white,
                    eyeStyle: const QrEyeStyle(color: Colors.black),
                    dataModuleStyle:
                        const QrDataModuleStyle(color: Colors.black),
                  ),
          ),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: SelectableText(
                setup.secret,
                style: TdFont.idNum.copyWith(color: p.text),
              ),
            ),
            const SizedBox(width: 8),
            TdButton(
              label: '复制',
              icon: Icons.copy,
              variant: TdButtonVariant.ghost,
              height: 32,
              onPressed: () => _copySecret(setup.secret),
            ),
          ],
        ),
        const SizedBox(height: 10),
        TdTextField(
          controller: _setupCodeCtrl,
          label: '6 位验证码',
          hint: '认证器当前显示的验证码',
          numeric: true,
          onChanged: (v) => _keepSixDigits(_setupCodeCtrl, v),
          onSubmitted: (_) => _enableTotp(),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: TdButton(
                label: '取消',
                variant: TdButtonVariant.ghost,
                onPressed: _totpBusy ? null : _cancelSetup,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: TdButton(
                label: _totpBusy ? '启用中…' : '启用',
                onPressed: _totpBusy ? null : _enableTotp,
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _disableView(TdPalette p) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          '关闭双因素认证需要输入认证器当前显示的 6 位验证码。',
          style: TdFont.small.copyWith(color: p.text2),
        ),
        const SizedBox(height: 10),
        TdTextField(
          controller: _disableCodeCtrl,
          label: '6 位验证码',
          hint: '认证器当前显示的验证码',
          numeric: true,
          onChanged: (v) => _keepSixDigits(_disableCodeCtrl, v),
          onSubmitted: (_) => _disableTotp(),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: TdButton(
                label: '取消',
                variant: TdButtonVariant.ghost,
                onPressed: _totpBusy ? null : _cancelDisable,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: TdButton(
                label: _totpBusy ? '关闭中…' : '关闭双因素',
                variant: TdButtonVariant.dangerOutline,
                onPressed: _totpBusy ? null : _disableTotp,
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _loggedInView(TdPalette p) {
    final user = _api.usernameSync;
    final server = _api.baseUrlSync;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            color: p.subtle,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: p.line),
          ),
          child: Row(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: p.success,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      user.isEmpty ? '云端账号' : user,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TdFont.label.copyWith(
                        color: p.text,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (server.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Text(
                        server,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TdFont.small.copyWith(color: p.muted),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '已登录',
                style: TdFont.small.copyWith(color: p.successText),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        // 双因素认证仅用于管理员后台；普通客户端账号不需要在 App 里绑定 TOTP，这里不展示。
        const SizedBox(height: 16),
        TdButton(
          label: _busy ? '正在退出…' : '退出登录',
          variant: TdButtonVariant.dangerOutline,
          expand: true,
          onPressed: _busy ? null : _logout,
        ),
        const SizedBox(height: 10),
        if (_error.isNotEmpty)
          Text(
            _error,
            textAlign: TextAlign.center,
            style: TdFont.small.copyWith(color: p.danger),
          )
        else
          Text(
            '退出后本地将不再保留登录凭据。',
            textAlign: TextAlign.center,
            style: TdFont.small.copyWith(color: p.muted),
          ),
      ],
    );
  }
}
