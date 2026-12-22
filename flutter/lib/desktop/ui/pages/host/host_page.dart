// 「本机被控」页：让别人来控制这台电脑。
//
// 布局：页头（共享状态胶囊）
//   ├ 主栏「连接信息」无框 section（设备 ID / 一次性密码 / 安全设置 /
//   │   服务开关 / 授权摘要 / 局域网 / 高级设置）
//   ├ 右 280 宽「配对二维码」列（左缘 1px 竖向虚线分隔）
//   └ 底部整行防诈骗提示
//
// 数据与逻辑全部复用现有实现，本文件不含新的网络代码：
//   * 连接地址 ............... tailcat-addr（tc 地址，与配对码里的一致；不是数字 ID）
//   * 配对地址/启动错误/中继 . tailcat-addr / tailcat-start-error / tailcat-relay-status
//   * 服务开关 ............... start_service() + kOptionStopService（tailDeskHostStopped 判定）
//   * 二维码 ................. TailDeskPairing.encode() + qr_flutter，遮罩用 TailDeskQrMask
//   * 安全设置 ............... TailDeskShareSettings 整块嵌入
//   * 自身探针需求 ........... TailDeskProbeScope / TailDeskProbeDemand
import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../../../common.dart' hide Dialog;
import '../../../../common/taildesk_pairing.dart';
import '../../../../common/taildesk_probe_demand.dart';
import '../../../../common/taildesk_qr_mask.dart';
import '../../../../common/taildesk_share_settings.dart';
import '../../../../consts.dart';
import '../../../../models/platform_model.dart';
import '../../../../models/relay_status.dart';
import '../../../../models/server_model.dart';
// 注意：这里**不再** import desktop_home_page / desktop_setting_page。
// 那两条 import 会和 desktop_tab_page → taildesk_main_page 一起构成
// taildesk_main_page → host_page → desktop_home_page → desktop_tab_page
// → taildesk_main_page 的循环。两个实现改由外壳（desktop_tab_page）通过
// [HostPage.onOpenSettings]、[HostPage.openSetPassword] 注入，见下方构造参数。
// 被控是否已停止的判定（含 Android 服务状态）复用旧被控首页的纯函数。
import '../../../pages/taildesk_native_home_page.dart' show tailDeskHostStopped;
import '../../../cloud/taildesk_short_id.dart';
import '../../tokens.dart';
import '../../widgets/common.dart';
import 'host_status.dart';

/// 被控页的四种状态：未运行 / 启动中 / 运行中 / 出错。
enum _HostPhase { stopped, starting, running, error }

class HostPage extends StatefulWidget {
  /// 当前时间（秒）。测试可注入，缺省取系统时间。
  final int Function()? now;

  /// 外层导航注入的「打开设置」动作。为 null 时不显示「高级设置」入口。
  ///
  /// 页面自己不再 import 设置页（会形成循环依赖），真实实现由
  /// `DesktopTabPage` 经 `TailDeskMainPage` 注入。
  final VoidCallback? onOpenSettings;

  /// 配对码里的设备名。缺省用本机主机名。
  final String? deviceName;

  /// 「设置固定密码」对话框。为 null 时不显示安全设置区块里的设密码入口。
  ///
  /// 同样不 import 桌面首页的实现，真实实现（`setPasswordDialog`）由外壳注入。
  final TailDeskSetPassword? openSetPassword;

  /// 紧凑布局：仅被控模式的小窗口（约 291×352）使用。
  /// 只保留状态、设备 ID、一次性密码、服务开关，不显示页头/二维码/设置入口。
  final bool compact;

  const HostPage({
    Key? key,
    this.now,
    this.onOpenSettings,
    this.deviceName,
    this.openSetPassword,
    this.compact = false,
  }) : super(key: key);

  @override
  State<HostPage> createState() => _HostPageState();
}

class _HostPageState extends State<HostPage> {
  Timer? _timer;
  final _qrMask = TailDeskQrMask();

  bool _loading = false;
  bool _busy = false;
  bool _forcePending = false;

  _HostPhase _phase = _HostPhase.starting;
  String _myId = '';
  String? _password;
  TailDeskPairing? _pairing;
  String? _code;
  String? _revokedAddress;
  // 二维码只跟配对码有关：码没变就不重算矩阵，避免无关 setState 时重复计算。
  String? _qrCacheCode;
  QrValidationResult? _qrCache;
  String _status = '正在生成配对码…';
  String? _hostError;
  String? _hostDetail;
  bool _hidden = false;
  bool _stopped = false;
  String _hostMode = 'host';
  bool _permissionMissing = false;
  bool _lanReady = false;
  bool _shareAllowed = false;
  int _connectedCount = 0;
  RelayStatus? _relay;
  String _sig = '';

  @override
  void initState() {
    super.initState();
    _shareAllowed = tailDeskShareSettingsAllowed();
    _loadPasswordModel();
    // 启动即尝试领取本机短 ID（未登录 / 无地址 / 云端不可达时静默跳过，保留旧值）。
    unawaited(TailDeskShortId.instance.ensureClaimed());
    _poll();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _poll());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  int _now() =>
      widget.now?.call() ?? DateTime.now().millisecondsSinceEpoch ~/ 1000;

  void _loadPasswordModel() {
    try {
      gFFI.serverModel.updatePasswordModel();
    } catch (_) {}
  }

  /// 配对码里带的设备名。Android 共享页有自己的取名实现，这里只覆盖桌面。
  String get _shareName {
    final explicit = widget.deviceName;
    if (explicit != null && explicit.isNotEmpty) return explicit;
    try {
      return Platform.localHostname;
    } catch (_) {
      return '';
    }
  }

  // ------------------------------------------------------------ 状态轮询

  String _relayDisplayKey(RelayStatus? relay) {
    if (relay == null) return '';
    // 只用会改变画面的字段。中继状态 JSON 里的 since_ms / last_probe_ms 每一拍都在变，
    // 之前把原始 JSON 放进渲染签名，导致整页每秒 setState 一次（表现为一闪一闪）。
    return [
      relay.running,
      relay.state,
      relay.regionCode,
      relay.probeRttMs ?? '',
      relay.lastError,
      relay.initStage,
      relay.initError,
      relay.rustInitError,
    ].join('|');
  }

  /// 渲染签名：只覆盖会改变页面显示的数据。1 秒轮询里绝大多数拍子这些值都不变，
  /// 用签名判断可以避免每秒整页重建（尤其是二维码矩阵的重复计算），消除卡顿/闪烁。
  String _buildSig() {
    int? ttlMin;
    final exp = _pairing?.expiresAt;
    if (exp != null) {
      final left = (exp - _now()).clamp(0, 24 * 60 * 60);
      ttlMin = (left + 59) ~/ 60;
    }
    return [
      _phase.index,
      _status,
      _hostError ?? '',
      _hostDetail ?? '',
      _hidden,
      _myId,
      _stopped,
      _hostMode,
      _permissionMissing,
      _lanReady,
      _connectedCount,
      _relayDisplayKey(_relay),
      _code ?? '',
      _password ?? '',
      ttlMin ?? -1,
    ].join('\u0001');
  }

  /// 应用字段变更，只有渲染结果真的变了才 setState。
  void _applyIfChanged(VoidCallback apply) {
    apply();
    final sig = _buildSig();
    if (sig == _sig) return;
    _sig = sig;
    if (mounted) setState(() {});
  }

  /// 每秒读一次现有数据源，按旧被控首页的规则推导四种状态。
  Future<void> _poll({bool force = false}) async {
    // 在途轮询没结束时的强制刷新不能直接丢掉：记下来，等这次跑完再补一拍，
    // 否则操作后的状态可能滞后一拍才显示。
    if (_loading) {
      if (force) _forcePending = true;
      return;
    }
    if (_busy && !force) return;
    _loading = true;
    try {
      // 被控页在场时持续上报探针需求（与旧被控首页一致）。
      TailDeskProbeDemand.publish(repeat: true);
      // 登录后 / 地址重置后补领短 ID；服务内部按 token、地址与失败间隔节流，
      // 每秒调用也只会低频请求云端，失败不影响页面。
      unawaited(TailDeskShortId.instance.ensureClaimed());
      final address = await bind.mainGetOption(key: 'tailcat-addr');
      final startError = await bind.mainGetOption(key: 'tailcat-start-error');
      final relayRaw =
          await bind.mainGetOption(key: 'tailcat-relay-status');
      final relay = RelayStatus.fromJson(relayRaw);
      final method = await bind.mainGetOption(key: kOptionVerificationMethod);
      final approveMode = await bind.mainGetOption(key: kOptionApproveMode);
      // 沿用现有约定：被控开关的实时状态挂在 GetX 的 'stop-service' 上。
      // 新外壳里它可能还没注册，注册了就同步过去，让设置页读到同一个值。
      final stoppedOption = await mainGetBoolOption(kOptionStopService);
      if (Get.isRegistered<RxBool>(tag: 'stop-service')) {
        final serviceStopped = Get.find<RxBool>(tag: 'stop-service');
        serviceStopped.value = stoppedOption;
      }
      // 桌面端是否在共享，取决于 host-mode 是否为 host 且 stop-service 未置位。
      // 之前只看 stop-service，切到「仅控制」后仍会显示正在共享。
      final hostMode = isDesktop
          ? await bind.mainGetOption(key: 'taildesk-host-mode')
          : 'host';
      if (hostMode != _hostMode) _hostMode = hostMode;
      final stopped = tailDeskHostStopped(
            serviceStopOption: stoppedOption,
            android: isAndroid,
            androidServiceStarted: gFFI.serverModel.isStart,
          ) ||
          (isDesktop && hostMode.isNotEmpty && hostMode != 'host');
      final permissionMissing =
          isAndroid && !stopped && !gFFI.serverModel.mediaOk;
      final password = await bind.mainGetTemporaryPassword();
      final connectedCount = int.tryParse(
              await bind.mainGetOption(key: 'taildesk-connected-count')) ??
          0;
      var lanReady = false;
      try {
        lanReady = await bind.mainGetOption(key: 'taildesk-lan-ready') == 'Y';
      } catch (_) {}
      // 访问方式为「点击确认」或用固定密码时，没有一次性密码可显示。
      final includesPassword =
          method != kUsePermanentPassword && approveMode != 'click';
      final usableAddress =
          includesPassword && password.isEmpty ? '' : address;

      if (!mounted) return;

      // 连接地址就是 tailcat 地址（tc…），不是旧的 RustDesk 数字 ID ——
      // 「远程控制」页只接受 tc 地址 / IP / lan: / 配对码，填数字 ID 会报「连接地址无效」。
      _myId = address.trim();
      _stopped = stopped;
      _permissionMissing = permissionMissing;
      _lanReady = lanReady;
      _connectedCount = connectedCount;
      _relay = relay;
      _password = includesPassword ? password : null;

      if (startError.trim().isNotEmpty) {
        final raw = startError.trim();
        final friendly = isInternalRelayError(raw);
        _applyIfChanged(() {
          _phase = _HostPhase.error;
          _pairing = null;
          _code = null;
          _relay = null;
          _hostError = friendly ? translate(relayUnreachableMessage) : raw;
          _hostDetail = friendly ? raw : null;
        });
        return;
      }
      _hostError = null;
      _hostDetail = null;

      if (usableAddress == _revokedAddress) {
        _applyIfChanged(() {
          _phase = _HostPhase.starting;
          _pairing = null;
          _code = null;
          _status = '正在更新配对码…';
        });
        return;
      }

      if (stopped || !TailDeskPairing.isAddress(usableAddress)) {
        _applyIfChanged(() {
          _pairing = null;
          _code = null;
          if (stopped) {
            _phase = _HostPhase.stopped;
            _status = '共享已停止';
          } else {
            _phase = _HostPhase.starting;
            final reconnecting = relay != null &&
                (relay.initFailure != null || relay.state == 'unreachable');
            _status = reconnecting ? '正在重连中继节点…' : '正在生成配对码…';
          }
        });
        return;
      }

      final now = _now();
      _revokedAddress = null;
      if (_pairing == null ||
          _pairing!.address != usableAddress ||
          _pairing!.password != _password ||
          _pairing!.name != _shareName ||
          _pairing!.expiresAt! <= now) {
        _pairing = TailDeskPairing(
          address: usableAddress,
          password: _password,
          name: _shareName,
          expiresAt: now + 600,
        );
        _code = _pairing!.encode(now: now);
      }
      _qrMask.onConnectedCount(connectedCount);
      _applyIfChanged(() {
        _phase = _HostPhase.running;
        _hidden = _qrMask.obscured;
        _status = relay != null && relay.state == 'unreachable'
            ? '正在切换中继节点…'
            : '正在共享';
      });
    } catch (_) {
      if (mounted) {
        _applyIfChanged(() {
          _phase = _HostPhase.error;
          _pairing = null;
          _code = null;
          _status = '无法读取共享状态';
          _hostError = translate('Unable to get pairing code, please try again');
          _hostDetail = null;
        });
      }
    } finally {
      _publishHostStatus();
      _loading = false;
      if (_forcePending) {
        _forcePending = false;
        Future<void>.microtask(() => _poll(force: true));
      }
    }
  }

  // ------------------------------------------------------------ 动作

  Future<void> _setService(bool on) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      if (isDesktop) {
        // 桌面端「共享」只切 host-mode（被控 / 仅控制）。之前走 start_service()
        // 写的是 stop-service，Rust 侧会据此装/卸 Windows 系统服务，每次弹 UAC。
        // host-mode 由 Rust 侧走 IPC / 本地线程起停，不需要管理员权限。
        final mode = on ? 'host' : 'control';
        await bind.mainSetOption(key: 'taildesk-host-mode', value: mode);
        if (await bind.mainGetOption(key: 'taildesk-host-mode') != mode) {
          throw StateError('host mode $mode not applied');
        }
        // host 模式在 Rust 侧会清掉 stop-service，这里同步给设置页的 RxBool。
        if (on && Get.isRegistered<RxBool>(tag: 'stop-service')) {
          Get.find<RxBool>(tag: 'stop-service').value = false;
        }
      } else if (isAndroid) {
        // Android 的共享开关必须走移动端前台服务：ServerModel.toggleService
        // 会先申请通知 / 悬浮窗权限，再由 MainService 发起系统录屏授权并调用
        // mainStartService；只写 stop-service 选项并不会拉起屏幕采集。
        if (on != gFFI.serverModel.isStart) {
          await gFFI.serverModel.toggleService();
        }
        if (Get.isRegistered<RxBool>(tag: 'stop-service')) {
          Get.find<RxBool>(tag: 'stop-service').value =
              !gFFI.serverModel.isStart;
        }
      } else {
        await start_service(on);
        if (Get.isRegistered<RxBool>(tag: 'stop-service')) {
          Get.find<RxBool>(tag: 'stop-service').value = !on;
        }
      }
      // 状态落盘后稍等一下再读回来。
      await Future<void>.delayed(const Duration(milliseconds: 400));
      await _poll(force: true);
    } catch (_) {
      if (mounted) showToast(translate('Operation failed, please try again'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _refreshPassword() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await refreshTailDeskDisplayedPassword(
        updateTemporary: () => bind.mainUpdateTemporaryPassword(),
        updateModel: () async {
          await gFFI.serverModel.updatePasswordModel();
        },
      );
      await _poll(force: true);
    } catch (_) {
      if (mounted) showToast(translate('Operation failed, please try again'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _resetAddress() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) {
        final p = TdPalette.of(context);
        return Dialog(
          backgroundColor: Colors.transparent,
          elevation: 0,
          insetPadding:
              const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
          child: Container(
            width: 420,
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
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
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  translate('Reset device address?'),
                  style: TdFont.panelTitle.copyWith(color: p.text),
                ),
                const SizedBox(height: 10),
                Text(
                  translate(
                      'This disconnects the current session and invalidates all old QR codes. Share the new code with the other person.'),
                  style: TdFont.desc
                      .copyWith(color: p.text2, height: 1.5),
                ),
                const SizedBox(height: 22),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TdButton(
                      label: translate('Cancel'),
                      variant: TdButtonVariant.ghost,
                      height: 36,
                      onPressed: () => Navigator.pop(context, false),
                    ),
                    const SizedBox(width: 8),
                    TdButton(
                      label: translate('Confirm reset'),
                      variant: TdButtonVariant.primary,
                      height: 36,
                      onPressed: () => Navigator.pop(context, true),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _phase = _HostPhase.starting;
      _revokedAddress = _pairing?.address ?? _revokedAddress;
      _pairing = null;
      _code = null;
      _status = '正在重置地址…';
    });
    try {
      final error = await bind.mainResetTaildeskAddress();
      if (error.isNotEmpty) throw FormatException(error);
    } catch (e) {
      // 重置失败（例如被控服务还在跑、或 IPC 超时）：撤销「等待新地址」标记，
      // 否则 _poll 会一直停在「正在更新配对码…」。
      if (mounted) {
        setState(() {
          _revokedAddress = null;
          _phase = _HostPhase.starting;
          _status = '正在生成配对码…';
        });
        showToast(e is FormatException
            ? e.message
            : translate('Operation failed, please try again'));
      }
    }
    await _poll(force: true);
  }

  void _copy(String value) {
    if (value.isEmpty) return;
    Clipboard.setData(ClipboardData(text: value));
    showToast(translate('Copied'));
  }

  void _copyShortId(String shortId) {
    final digits = shortId.replaceAll(RegExp(r'[^0-9]'), '');
    if (digits.isEmpty) return;
    Clipboard.setData(ClipboardData(text: digits));
    showToast('已复制短 ID');
  }

  /// 查看完整 tc… 地址：列表里默认折叠为「前 14 + … + 后 6」，这里展示全文，
  /// 也可以一键复制完整地址（复制能力始终针对完整地址，不复制截断文本）。
  Future<void> _showFullAddress(String address) async {
    if (address.isEmpty) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        final p = TdPalette.of(dialogContext);
        return AlertDialog(
          key: const ValueKey('host-full-address-dialog'),
          backgroundColor: p.surface,
          title: Text(
            '完整连接地址',
            style: TdFont.panelTitle.copyWith(color: p.text),
          ),
          content: SizedBox(
            width: 440,
            child: SelectableText(
              address,
              key: const ValueKey('host-full-address'),
              style: TdFont.body.copyWith(color: p.text),
            ),
          ),
          actions: [
            TdButton(
              label: '关闭',
              variant: TdButtonVariant.ghost,
              height: 34,
              onPressed: () => Navigator.of(dialogContext).pop(),
            ),
            TdButton(
              label: '复制完整地址',
              variant: TdButtonVariant.primary,
              height: 34,
              onPressed: () {
                _copy(address);
                Navigator.of(dialogContext).pop();
              },
            ),
          ],
        );
      },
    );
  }

  void _copyPairing() {
    final pairing = _pairing;
    if (pairing == null) return;
    try {
      _copy(pairing.encode(now: _now()));
    } on FormatException {
      // 配对码刚好过期：马上刷新一次，再让用户重试。
      _poll(force: true);
      showToast('配对码刚过期，正在刷新，请稍后再复制');
    }
  }

  void _toggleQrMask() {
    setState(() {
      if (_qrMask.obscured) {
        _qrMask.show();
      } else {
        _qrMask.hide();
      }
      _hidden = _qrMask.obscured;
    });
  }

  void _openSettings() {
    // 没有注入就什么都不做（对应入口在 _infoCard 里已经隐藏）。
    widget.onOpenSettings?.call();
  }

  // ------------------------------------------------------------ 二维码

  Widget _buildQr(double size, Key key) {
    final code = _code;
    if (code == null) return const SizedBox.shrink();
    final p = TdPalette.of(context);
    if (_qrCacheCode != code) {
      _qrCacheCode = code;
      _qrCache = QrValidator.validate(
        data: code,
        version: QrVersions.auto,
        errorCorrectionLevel: QrErrorCorrectLevel.M,
      );
    }
    final validation = _qrCache!;
    final qr = validation.qrCode;
    if (qr == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Text(
            translate(
                'Pairing code is too long for a QR image. Copy the text instead.'),
            textAlign: TextAlign.center,
            style: TdFont.desc.copyWith(color: p.text2),
          ),
        ),
      );
    }
    final quietZone = (size * 4 / (qr.moduleCount + 8)).ceilToDouble();
    return QrImageView.withQr(
      key: key,
      qr: qr,
      errorCorrectionLevel: QrErrorCorrectLevel.M,
      size: size,
      padding: EdgeInsets.all(quietZone),
      backgroundColor: Colors.white,
      eyeStyle: QrEyeStyle(color: p.text),
      dataModuleStyle: QrDataModuleStyle(color: p.text),
    );
  }

  /// 灰底「点击显示」遮罩。有人在看屏幕时由 TailDeskQrMask 自动盖上。
  Widget _maskedQr(TdPalette p) {
    return GestureDetector(
      key: const ValueKey('host-qr-mask'),
      onTap: _toggleQrMask,
      child: ColoredBox(
        color: p.subtle,
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.visibility_off_outlined, size: 24, color: p.muted),
              const SizedBox(height: 8),
              Text('点击显示', style: TdFont.label.copyWith(color: p.text2)),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _openQrFullscreen() async {
    if (_code == null || _hidden) return;
    await showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: translate('Close'),
      barrierColor: Colors.black87,
      pageBuilder: (context, _, __) {
        return Material(
          color: Colors.black,
          child: SafeArea(
            child: LayoutBuilder(builder: (context, constraints) {
              const button = 48.0;
              final wide = constraints.maxWidth >= constraints.maxHeight;
              final short = wide ? constraints.maxHeight : constraints.maxWidth;
              final along =
                  wide ? constraints.maxWidth - button : constraints.maxHeight - button;
              final size = math.min(short, math.max(along, 0.0));
              final qr = ColoredBox(
                color: Colors.white,
                child: _buildQr(size, const ValueKey('host-qr-full')),
              );
              final close = IconButton(
                tooltip: translate('Close'),
                color: Colors.white,
                onPressed: () => Navigator.of(context).pop(),
                icon: const Icon(Icons.close),
              );
              final code = SizedBox(width: size, height: size, child: qr);
              if (wide) {
                return Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [code, close],
                );
              }
              return Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [code, close],
              );
            }),
          ),
        );
      },
    );
  }

  String? _ttlLabel() {
    final expires = _pairing?.expiresAt;
    if (expires == null) return null;
    final left = (expires - _now()).clamp(0, 24 * 60 * 60);
    // 进位到分钟，胶囊上的数字在那分钟走完前都不会少一格。
    final minutes = (left + 59) ~/ 60;
    return translate('QR refreshes in {$minutes} min');
  }

  // ------------------------------------------------------------ 右侧二维码列

  Widget _qrCard(TdPalette p) {
    return TdCard(
      title: '配对二维码',
      padding: EdgeInsets.zero,
      trailing: _phase == _HostPhase.running && _code != null
          ? SizedBox(
              width: 28,
              height: 28,
              child: IconButton(
              tooltip: translate(_hidden ? 'Show QR code' : 'Hide QR code'),
              iconSize: 17,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints.tightFor(width: 28, height: 28),
              icon: Icon(
                _hidden ? Icons.visibility_off_outlined : Icons.visibility_outlined,
                color: p.muted,
              ),
              onPressed: _toggleQrMask,
            ),
            )
          : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: p.line),
            ),
            clipBehavior: Clip.antiAlias,
            child: AspectRatio(
              aspectRatio: 1,
              child: _qrBody(p),
            ),
          ),
          if (_phase == _HostPhase.running) ...[
            const SizedBox(height: 14),
            Center(child: _ttlPill(p)),
            const SizedBox(height: 12),
            TdButton(
              label: translate('Copy pairing code'),
              variant: TdButtonVariant.primary,
              height: 36,
              expand: true,
              onPressed: _busy ? null : _copyPairing,
            ),
            if (isAndroid || bind.isDisableSettings())
              const SizedBox.shrink()
            else ...[
              const SizedBox(height: 8),
              TdButton(
                label: translate('Reset address'),
                variant: TdButtonVariant.ghost,
                height: 36,
                expand: true,
                onPressed: _busy || (_pairing == null && _revokedAddress == null)
                    ? null
                    : _resetAddress,
              ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _qrBody(TdPalette p) {
    switch (_phase) {
      case _HostPhase.running:
        if (_code == null) return _placeholder(p, Icons.qr_code_2, '二维码生成中');
        if (_hidden) return _maskedQr(p);
        return GestureDetector(
          onTap: _openQrFullscreen,
          child: ColoredBox(
            color: Colors.white,
            child: LayoutBuilder(
              builder: (context, constraints) {
                final side = constraints.maxWidth.isFinite
                    ? constraints.maxWidth
                    : 220.0;
                return Center(child: _buildQr(side, const ValueKey('host-qr')));
              },
            ),
          ),
        );
      case _HostPhase.starting:
        return ColoredBox(
          color: p.subtle,
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: p.accentInk,
                  ),
                ),
                const SizedBox(height: 12),
                Text('正在生成配对码…',
                    style: TdFont.desc.copyWith(color: p.text2)),
              ],
            ),
          ),
        );
      case _HostPhase.stopped:
        return ColoredBox(
          color: p.subtle,
          child: TdEmptyState(
            icon: Icons.qr_code_2,
            title: '共享后显示',
            hint: _outgoingOnly ? '当前版本不提供被控功能' : '打开下方服务开关即可生成',
          ),
        );
      case _HostPhase.error:
        return ColoredBox(
          color: p.subtle,
          child: TdEmptyState(
            icon: Icons.error_outline,
            title: '二维码不可用',
            hint: '见右侧错误详情',
            action: TdButton(
              label: translate('Retry'),
              variant: TdButtonVariant.secondary,
              height: 34,
              onPressed: _busy ? null : () => _poll(force: true),
            ),
          ),
        );
    }
  }

  Widget _placeholder(TdPalette p, IconData icon, String title) {
    return ColoredBox(
      color: p.subtle,
      child: TdEmptyState(icon: icon, title: title),
    );
  }

  Widget _ttlPill(TdPalette p) {
    final ttl = _ttlLabel();
    if (ttl == null) return const SizedBox.shrink();
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: p.subtle,
        borderRadius: BorderRadius.circular(TdSpace.tagRadius),
        border: Border.all(color: p.line),
      ),
      child: Text(
        ttl,
        style: TdFont.small.copyWith(
          color: p.text2,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
    );
  }

  // ------------------------------------------------------------ 右侧连接信息卡片

  bool get _outgoingOnly => bind.isOutgoingOnly();

  String get _approveModeText {
    switch (gFFI.serverModel.approveMode) {
      case 'click':
        return '点击确认';
      case 'password':
        return '密码';
      default:
        return '密码或点击';
    }
  }

  String get _methodText {
    switch (gFFI.serverModel.verificationMethod) {
      case kUsePermanentPassword:
        return '固定密码';
      case kUseTemporaryPassword:
        return '一次性密码';
      default:
        return '一次性 + 固定密码';
    }
  }

  Widget _infoCard(TdPalette p) {
    final serviceOn = !_stopped;
    final canControl = !_outgoingOnly;
    final relayRow = _relayRow(p);
    return TdCard(
      title: '连接信息',
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          // 预置密码安全警告：和旧首页一致，仅被动连接模式不显示。
          if (!_outgoingOnly) buildPresetPasswordWarning(),
          if (_outgoingOnly)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                  TdSpace.rowL, 0, TdSpace.rowL, 12),
              child: InfoBanner(
                tone: TdTone.danger,
                icon: Icons.block,
                text: '当前为「仅主动连接」模式，本机不能被其他人控制',
              ),
            ),
          if (_permissionMissing)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                  TdSpace.rowL, 0, TdSpace.rowL, 12),
              child: InfoBanner(
                tone: TdTone.busy,
                icon: Icons.screen_share_outlined,
                text: '缺少屏幕录制权限，开启后其他人才能看到画面',
              ),
            ),
          if (_phase == _HostPhase.error) _errorBlock(p),
          _shortIdRow(p),
          TdDivider(),
          _idRow(p),
          TdDivider(),
          _passwordRow(p),
          TdDivider(),
          if (_shareAllowed && widget.openSetPassword != null) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(
                  TdSpace.rowL, TdSpace.rowV2, TdSpace.rowL, TdSpace.rowV2),
              child: TailDeskShareSettings(
                openSetPassword: widget.openSetPassword!,
              ),
            ),
            TdDivider(),
          ],
          TdSwitchRow(
            label: '共享这台设备',
            description: isWeb
                ? '网页版不能作为被控端'
                : (_outgoingOnly
                    ? '当前版本不提供被控功能'
                    : (serviceOn ? '连接时需按下方授权方式验证' : '开启后可接收远程连接')),
            value: serviceOn,
            enabled: !_busy && !isWeb && canControl,
            onChanged: (!isWeb && canControl) ? _setService : null,
          ),
          TdDivider(),
          if (relayRow != null) ...[
            relayRow,
            TdDivider(),
          ],
          SettingRow(
            label: '当前授权',
            description: '访问方式：$_approveModeText · 密码类型：$_methodText',
            control: Text(
              '$_connectedCount 个连接',
              style: TdFont.body.copyWith(color: p.text2),
            ),
          ),
          TdDivider(),
          SettingRow(
            label: '局域网共享',
            description: '同一局域网内的设备可直接连接',
            control: Text(
              _lanReady ? '已就绪' : '未就绪',
              style: TdFont.body.copyWith(
                color: _lanReady ? p.successText : p.muted,
              ),
            ),
          ),
          if (!bind.isDisableSettings() && widget.onOpenSettings != null) ...[
            TdDivider(),
            SettingRow(
              label: '高级设置',
              description: '访问权限、录屏与输入权限等',
              control: Icon(Icons.chevron_right, size: 18, color: p.muted),
              onTap: _openSettings,
            ),
          ],
        ],
      ),
    );
  }

  Widget? _relayRow(TdPalette p) {
    final relay = _relay;
    if (relay == null || !relay.hasChip) return null;
    late String label;
    late int tone;
    switch (relay.state) {
      case 'reachable':
        final rtt = relay.probeRttMs;
        label = rtt == null ? '中继可达' : '中继可达 $rtt ms';
        tone = TdTone.online;
        break;
      case 'unreachable':
        label = '中继不可达，正在切换节点';
        tone = TdTone.busy;
        break;
      default:
        label = '中继连接中';
        tone = TdTone.busy;
        break;
    }
    return SettingRow(
      label: '中继服务',
      description: '无法直连时自动通过中继连接',
      control: StatusPill(label: label, tone: tone),
    );
  }

  Widget _idRow(TdPalette p) {
    final address = _myId;
    final display = address.isEmpty ? '—' : _shortAddress(address);
    return SettingRow(
      label: '连接地址',
      description: '点击眼睛图标查看完整地址，或直接复制地址',
      control: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Tooltip(
            message: address.isEmpty ? '当前没有可用地址' : address,
            child: Text(display, style: TdFont.idNum.copyWith(color: p.text)),
          ),
          const SizedBox(width: 4),
          IconButton(
            tooltip: '查看完整地址',
            iconSize: 16,
            constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
            padding: EdgeInsets.zero,
            icon: Icon(Icons.visibility_outlined, color: p.muted),
            onPressed: address.isEmpty ? null : () => _showFullAddress(address),
          ),
          IconButton(
            tooltip: '复制完整地址',
            iconSize: 16,
            constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
            padding: EdgeInsets.zero,
            icon: Icon(Icons.copy_rounded, color: p.muted),
            onPressed: address.isEmpty ? null : () => _copy(address),
          ),
        ],
      ),
    );
  }

  /// 短 ID 区：已分配时大字显示 9 位分组短 ID（xxx xxx xxx）并带复制按钮；
  /// 未分配时按登录态显示「未分配（登录后自动获取）」等提示，不占过多高度。
  Widget _shortIdRow(TdPalette p) {
    final service = TailDeskShortId.instance;
    return AnimatedBuilder(
      animation: service,
      builder: (context, _) {
        final sid = service.shortId;
        if (sid.isNotEmpty) {
          final formatted = TailDeskShortId.format(sid);
          return Padding(
            padding: const EdgeInsets.fromLTRB(
                TdSpace.rowL, TdSpace.rowV2, TdSpace.rowL, TdSpace.rowV2),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Text('短 ID',
                              style: TdFont.label.copyWith(color: p.text)),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              '发给对方，在「远程控制」页输入这 9 位数字即可连接',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TdFont.desc.copyWith(color: p.text2),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      SelectableText(
                        formatted,
                        key: const ValueKey('host-short-id'),
                        style: TdFont.idNum.copyWith(
                          color: p.text,
                          fontSize: TdFont.pageTitle.fontSize,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 1.2,
                          height: 1.15,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Tooltip(
                  message: '复制短 ID',
                  child: IconButton(
                    key: const ValueKey('host-short-id-copy'),
                    tooltip: '复制短 ID',
                    iconSize: 18,
                    constraints:
                        const BoxConstraints(minWidth: 34, minHeight: 34),
                    padding: EdgeInsets.zero,
                    icon: Icon(Icons.copy_rounded, color: p.muted),
                    onPressed: () => _copyShortId(sid),
                  ),
                ),
              ],
            ),
          );
        }
        final hint = service.loggedIn
            ? (service.claiming ? '未分配（正在获取…）' : '未分配（暂未获取到，稍后自动重试）')
            : '未分配（登录后自动获取）';
        return Padding(
          padding: const EdgeInsets.fromLTRB(
              TdSpace.rowL, TdSpace.rowV2, TdSpace.rowL, TdSpace.rowV2),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '短 ID：$hint',
                  key: const ValueKey('host-short-id-empty'),
                  style: TdFont.desc.copyWith(color: p.text2),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  /// tailcat 地址很长（>40 字符），列表里只显示首尾，完整值靠 tooltip / 复制。
  String _shortAddress(String address) {
    if (address.length <= 22) return address;
    return '${address.substring(0, 14)}…${address.substring(address.length - 6)}';
  }

  Widget _passwordRow(TdPalette p) {
    final usable = _password != null && _password!.isNotEmpty && !_stopped;
    final value = usable ? _password! : '—';
    final hint = !usable
        ? (_stopped
            ? '服务停止后没有一次性密码'
            : (_approveModeText == '点击确认'
                ? '当前为点击确认，不需要密码'
                : '当前使用固定密码'))
        : '每次刷新后旧密码立即失效';
    return SettingRow(
      label: '一次性密码',
      description: hint,
      control: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(value, style: TdFont.idNum.copyWith(color: p.text)),
          const SizedBox(width: 4),
          IconButton(
            tooltip: translate('Copy'),
            iconSize: 16,
            constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
            padding: EdgeInsets.zero,
            icon: Icon(Icons.copy_rounded, color: p.muted),
            onPressed: usable ? () => _copy(_password!) : null,
          ),
          IconButton(
            tooltip: translate('Refresh password'),
            iconSize: 16,
            constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
            padding: EdgeInsets.zero,
            icon: Icon(Icons.refresh, color: p.muted),
            onPressed: _busy || !usable ? null : _refreshPassword,
          ),
        ],
      ),
    );
  }

  /// 错误详情：折叠区，保留底层原文以便排查。
  Widget _errorBlock(TdPalette p) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(TdSpace.rowL, 0, TdSpace.rowL, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          InfoBanner(
            tone: TdTone.danger,
            icon: Icons.error_outline,
            text: _hostError ?? _status,
          ),
          if (_hostDetail != null)
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              childrenPadding: const EdgeInsets.only(left: 8, bottom: 8),
              iconColor: p.muted,
              collapsedIconColor: p.muted,
              title: Text(
                translate('Error details'),
                style: TdFont.desc.copyWith(color: p.danger),
              ),
              children: [
                Align(
                  alignment: Alignment.centerLeft,
                  child: SelectableText(
                    _hostDetail!,
                    style: TdFont.small.copyWith(color: p.text2),
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }

  // ------------------------------------------------------------ 页头

  /// 当前被控状态 → (文案, tone)，页头胶囊和其它页面共用同一份。
  (String, int) _hostStatusSpec() {
    if (_outgoingOnly) return ('不可被控', TdTone.offline);
    switch (_phase) {
      case _HostPhase.running:
        if (_relay?.state == 'unreachable') return ('重连中', TdTone.busy);
        return ('正在共享', TdTone.online);
      case _HostPhase.starting:
        final reconnecting = _relay != null &&
            (_relay!.initFailure != null || _relay!.state == 'unreachable');
        if (reconnecting) return ('重连中', TdTone.busy);
        return ('启动中', TdTone.busy);
      case _HostPhase.error:
        return ('启动失败', TdTone.danger);
      case _HostPhase.stopped:
        return ('共享已停止', TdTone.offline);
    }
  }

  void _publishHostStatus() {
    if (!mounted) return;
    final spec = _hostStatusSpec();
    TailDeskHostStatus.set(spec.$1, spec.$2);
  }

  Widget _statusPill() {
    final spec = _hostStatusSpec();
    return StatusPill(
      label: spec.$1,
      tone: spec.$2,
      pulse: !_outgoingOnly && _phase == _HostPhase.starting,
    );
  }

  // ------------------------------------------------------------ 紧凑布局（仅被控）

  /// 紧凑窗口里的开关：和中栏 TdSwitchRow 同一套金 track / 白 thumb 配色，
  /// 不跟随全局旧的 Material 蓝色。
  Widget _hostSwitch(
    TdPalette p, {
    required bool value,
    ValueChanged<bool>? onChanged,
  }) {
    final enabled = onChanged != null;
    return Switch(
      value: value,
      onChanged: onChanged,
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

  Widget _compactInfoRow(
    TdPalette p, {
    required String label,
    required String value,
    VoidCallback? onCopy,
    VoidCallback? onView,
    bool showRefresh = false,
    VoidCallback? onRefresh,
    TextStyle? valueStyle,
    Key? valueKey,
  }) {
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label, style: TdFont.small.copyWith(color: p.muted)),
              const SizedBox(height: 2),
              Text(
                value,
                key: valueKey,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: valueStyle ??
                    TdFont.idNum.copyWith(color: p.text, fontSize: 16),
              ),
            ],
          ),
        ),
        if (onView != null)
          IconButton(
            tooltip: '查看完整地址',
            iconSize: 17,
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
            padding: EdgeInsets.zero,
            icon: Icon(Icons.visibility_outlined, color: p.muted),
            onPressed: onView,
          ),
        IconButton(
          tooltip: onView != null ? '复制完整地址' : translate('Copy'),
          iconSize: 17,
          visualDensity: VisualDensity.compact,
          constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
          padding: EdgeInsets.zero,
          icon: Icon(Icons.copy_rounded, color: p.muted),
          onPressed: onCopy,
        ),
        if (showRefresh)
          IconButton(
            tooltip: translate('Refresh password'),
            iconSize: 17,
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
            padding: EdgeInsets.zero,
            icon: Icon(Icons.refresh, color: p.muted),
            onPressed: onRefresh,
          ),
      ],
    );
  }

  /// 紧凑窗口的短 ID 行：已分配时用较大字号展示分组数字并带复制；
  /// 未分配时显示轻量提示（登录后自动获取 / 正在获取 / 稍后重试）。
  Widget _compactShortIdRow(TdPalette p) {
    final service = TailDeskShortId.instance;
    return AnimatedBuilder(
      animation: service,
      builder: (context, _) {
        final sid = service.shortId;
        if (sid.isNotEmpty) {
          return _compactInfoRow(
            p,
            label: '短 ID',
            value: TailDeskShortId.format(sid),
            valueKey: const ValueKey('host-short-id-compact'),
            valueStyle: TdFont.idNum.copyWith(
              color: p.text,
              fontSize: 20,
              fontWeight: FontWeight.w700,
            ),
            onCopy: () => _copyShortId(sid),
          );
        }
        final hint = service.loggedIn
            ? (service.claiming ? '未分配（正在获取…）' : '未分配（稍后自动重试）')
            : '未分配（登录后自动获取）';
        return _compactInfoRow(
          p,
          label: '短 ID',
          value: hint,
          valueKey: const ValueKey('host-short-id-empty-compact'),
          valueStyle: TdFont.small.copyWith(color: p.text2),
          onCopy: null,
        );
      },
    );
  }

  Widget _compactBody(TdPalette p) {
    final serviceOn = !_stopped;
    final canControl = !_outgoingOnly;
    final id = _myId.isEmpty ? '—' : _shortAddress(_myId);
    final usable = _password != null && _password!.isNotEmpty && !_stopped;
    final password = usable ? _password! : '—';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
            child: Row(
              children: [
                Expanded(
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: _statusPill(),
                  ),
                ),
                if (_busy)
                  SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: p.accentInk,
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (!_outgoingOnly) buildPresetPasswordWarning(),
                  if (_permissionMissing)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Text(
                        '缺少屏幕录制权限，开启后其他人才能看到画面',
                        style: TdFont.small.copyWith(color: p.warnText),
                      ),
                    ),
                  if (_phase == _HostPhase.error && _hostError != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Text(
                        _hostError!,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TdFont.small.copyWith(color: p.danger),
                      ),
                    ),
                  _compactShortIdRow(p),
                  _compactInfoRow(
                    p,
                    label: '连接地址',
                    value: id,
                    onCopy: _myId.isEmpty ? null : () => _copy(_myId),
                    onView: _myId.isEmpty ? null : () => _showFullAddress(_myId),
                  ),
                  _compactInfoRow(
                    p,
                    label: '一次性密码',
                    value: password,
                    onCopy: usable ? () => _copy(_password!) : null,
                    showRefresh: true,
                    onRefresh: _busy || !usable ? null : _refreshPassword,
                  ),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '共享这台设备',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TdFont.label.copyWith(color: p.text),
                        ),
                      ),
                      _hostSwitch(
                        p,
                        value: serviceOn,
                        onChanged: (!isWeb && canControl && !_busy)
                            ? _setService
                            : null,
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = TdPalette.of(context);
    if (widget.compact) {
      return TailDeskProbeScope(child: _compactBody(p));
    }
    final page = TailDeskProbeScope(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PageHeader(
            title: '本机被控',
            subtitle: '只向信任的人提供连接信息',
            trailing: _statusPill(),
          ),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(
                  TdSpace.page, 12, TdSpace.page, 24),
              child: LayoutBuilder(builder: (context, constraints) {
                final available = constraints.maxWidth;
                // 主栏至少留 ~450 宽才并排；更窄时回退为上下排，避免 Row 溢出。
                const twoColumnMinWidth = 760.0;
                final Widget columns;
                if (available >= twoColumnMinWidth) {
                  final mainWidth = available -
                      TdSpace.secondColW -
                      24 -
                      1 -
                      24;
                  columns = Stack(
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SizedBox(width: mainWidth, child: _infoCard(p)),
                          const SizedBox(width: 24),
                          const SizedBox(width: 1),
                          SizedBox(
                            width: TdSpace.secondColW,
                            child: Padding(
                              padding: const EdgeInsets.only(left: 24),
                              child: _qrCard(p),
                            ),
                          ),
                        ],
                      ),
                      // 右栏左缘的竖向虚线：随整行高度拉伸。
                      Positioned(
                        top: 0,
                        bottom: 0,
                        left: mainWidth + 24,
                        width: 1,
                        child: const TdVerticalDashedDivider(),
                      ),
                    ],
                  );
                } else {
                  columns = Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _infoCard(p),
                      const SizedBox(height: TdSpace.block),
                      const TdDivider(),
                      const SizedBox(height: TdSpace.block),
                      Center(
                        child: ConstrainedBox(
                          constraints:
                              const BoxConstraints(maxWidth: 280),
                          child: _qrCard(p),
                        ),
                      ),
                    ],
                  );
                }
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    columns,
                    const SizedBox(height: TdSpace.block),
                    InfoBanner(
                      tone: TdTone.busy,
                      icon: Icons.verified_user,
                      text: translate('Stranger asks you to share? Hang up'),
                    ),
                  ],
                );
              }),
            ),
          ),
        ],
      ),
    );
    if (!isWindows) return page;
    return DefaultTextStyle.merge(
      style: const TextStyle(fontFamily: 'Microsoft YaHei UI'),
      child: page,
    );
  }
}
