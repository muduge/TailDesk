import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../common.dart';
import '../../common/taildesk_connect_target.dart';
import 'package:qr_code_scanner/qr_code_scanner.dart';

import '../../common/taildesk_pairing.dart';

class TailDeskScanPage extends StatefulWidget {
  final Future<TailDeskPairing?> Function()? pickImage;
  final int Function()? now;
  // true：接受任意可被 parseTailDeskConnectInput 解析的二维码文本
  //（9 位短 ID / TAILDESK: 配对码 / tc… 地址 / lan: / IP），并以原始文本
  // String 返回给调用方统一走 connectTailDeskInput；false：只收配对码并
  // 返回 TailDeskPairing（保持旧调用方与测试的行为）。
  final bool acceptConnectInput;

  const TailDeskScanPage(
      {super.key, this.pickImage, this.now, this.acceptConnectInput = false});

  @override
  State<TailDeskScanPage> createState() => _TailDeskScanPageState();
}

class _TailDeskScanPageState extends State<TailDeskScanPage>
    with WidgetsBindingObserver {
  final _qrKey = GlobalKey(debugLabel: 'taildesk-camera');
  QRViewController? _controller;
  StreamSubscription<Barcode>? _subscription;
  Future<bool> _cameraWork = Future.value(true);
  bool _active = true;
  bool _busy = false;
  bool _finished = false;
  bool _permissionDenied = false;
  String? _error;
  String? _lastRejectedCode;
  int _lastRejectedAt = 0;

  int _now() =>
      widget.now?.call() ?? DateTime.now().millisecondsSinceEpoch ~/ 1000;

  @override
  void initState() {
    super.initState();
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _active = lifecycle == null || lifecycle == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _active = state == AppLifecycleState.resumed;
    _syncCamera();
  }

  Future<bool> _syncCamera() {
    final controller = _controller;
    return _cameraWork = _cameraWork.then((_) async {
      if (!mounted || controller != _controller) {
        return false;
      }
      if (controller == null) return true;
      try {
        if (_active && !_busy && !_finished && !_permissionDenied) {
          await controller.resumeCamera();
        } else {
          await controller.pauseCamera();
        }
        return true;
      } catch (_) {
        if (mounted) {
          setState(() => _error = translate(
              'Camera operation failed. Go back and reopen the scanner'));
        }
        return false;
      }
    });
  }

  void _onCreated(QRViewController controller) {
    if (!mounted) {
      controller.dispose();
      return;
    }
    _controller = controller;
    _subscription = controller.scannedDataStream.listen((barcode) {
      if (barcode.code != null && !_permissionDenied) {
        _readCode(barcode.code!);
      }
    }, onError: (_) {
      if (mounted) {
        setState(() =>
            _error = translate('Scan failed. Go back and reopen the camera'));
      }
    });
    if (!_active) _syncCamera();
  }

  void _readCode(String code) {
    if (!mounted || !_active || _busy || _finished) return;
    if (widget.acceptConnectInput) {
      final raw = code.trim();
      if (raw.isEmpty) return;
      final target = parseTailDeskConnectInput(raw, now: _now());
      if (!target.ok) {
        _rejectRaw(raw, _rawErrorText(target.error));
        return;
      }
      _finishRaw(raw);
      return;
    }
    try {
      final pairing = TailDeskPairing.parse(code, now: _now());
      _finish(pairing);
    } on FormatException catch (error) {
      final message = translate(error.message);
      if (_error != message) {
        setState(() => _error = message);
      }
    }
  }

  String _rawErrorText(String? error) {
    if (error == null || error == kTailDeskInvalidInput) {
      return '无法识别该二维码，请扫描 TailDesk 的配对二维码或连接地址';
    }
    if (error.contains('expired')) {
      return '二维码已过期，请让对方刷新二维码后重试';
    }
    if (error.contains('version')) {
      return '二维码版本不受支持，请升级 TailDesk';
    }
    if (error.contains('address')) {
      return '二维码中的连接地址无效，请刷新后重试';
    }
    return '无法识别该二维码，请扫描 TailDesk 的配对二维码或连接地址';
  }

  void _rejectRaw(String code, String message) {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (code == _lastRejectedCode && now - _lastRejectedAt < 1500) return;
    _lastRejectedCode = code;
    _lastRejectedAt = now;
    if (mounted) setState(() => _error = message);
    showToast(message);
  }

  Future<void> _finishRaw(String code) async {
    if (!mounted || _finished) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final paused = await _syncCamera();
    if (!mounted) return;
    try {
      if (!paused) return;
      if (!_active) {
        throw const FormatException(
            'Scanning is paused. Return to the app and scan again');
      }
      final target = parseTailDeskConnectInput(code, now: _now());
      if (!target.ok) {
        throw FormatException(_rawErrorText(target.error));
      }
      _finished = true;
      HapticFeedback.mediumImpact();
      Navigator.of(context).pop(code);
    } on FormatException catch (error) {
      final message = error.message.toString();
      if (mounted) {
        setState(() => _error = message);
        showToast(message);
      }
    } finally {
      if (mounted && !_finished) {
        setState(() => _busy = false);
        await _syncCamera();
      }
    }
  }

  Future<void> _finish(TailDeskPairing pairing,
      {bool fromImage = false}) async {
    if (!mounted || _finished) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final paused = await _syncCamera();
    if (!mounted) return;
    try {
      if (!paused) return;
      if (!_active || (!fromImage && _permissionDenied)) {
        throw FormatException(
            translate('Scanning is paused. Return to the app and scan again'));
      }
      final encoded = pairing.encode(now: _now());
      _finished = true;
      if (widget.acceptConnectInput) {
        HapticFeedback.mediumImpact();
        Navigator.of(context).pop(encoded);
      } else {
        Navigator.of(context).pop(pairing);
      }
    } on FormatException catch (error) {
      setState(() => _error = translate(error.message));
    } finally {
      if (mounted && !_finished) {
        setState(() => _busy = false);
        await _syncCamera();
      }
    }
  }

  Future<void> _pickImage() async {
    if (_busy || _finished) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    await _syncCamera();
    try {
      final pairing = await widget.pickImage!();
      if (mounted && pairing != null) await _finish(pairing, fromImage: true);
    } on FormatException catch (error) {
      if (mounted) setState(() => _error = translate(error.message));
    } catch (_) {
      if (mounted)
        setState(() => _error = translate(
            'Unable to read the QR image. Please choose another one'));
    } finally {
      if (mounted && !_finished) {
        setState(() => _busy = false);
        await _syncCamera();
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
            title: Text(widget.acceptConnectInput
                ? '扫一扫'
                : translate('Scan to connect to TailDesk'))),
        body: Column(children: [
          Expanded(
            child: QRView(
              key: _qrKey,
              onQRViewCreated: _onCreated,
              formatsAllowed: const [BarcodeFormat.qrcode],
              overlay: QrScannerOverlayShape(
                borderColor: Colors.white,
                borderWidth: 4,
                cutOutSize: 240,
              ),
              onPermissionSet: (_, granted) {
                if (!mounted) return;
                setState(() {
                  _permissionDenied = !granted;
                  _error = granted
                      ? null
                      : (widget.acceptConnectInput
                          ? '相机权限已被拒绝，请到系统设置 → 应用 → TailDesk → 权限中开启相机权限，然后返回重新打开扫一扫，或从相册选择二维码'
                          : translate(
                              'Camera permission is required. Allow it in system settings, then reopen the scanner, or load an image'));
                });
                if (!granted) _syncCamera();
              },
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text(_busy
                ? (widget.acceptConnectInput
                    ? '正在准备连接…'
                    : translate('Reading and preparing the connection...'))
                : (widget.acceptConnectInput
                    ? '将对方设备「本机被控」页上的二维码放入框内'
                    : translate(
                        'Place the other device’s TailDesk QR code in the frame'))),
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Text(_error!, key: const ValueKey('taildesk-scan-error')),
            ),
          if (widget.pickImage != null)
            TextButton.icon(
              onPressed: _busy ? null : _pickImage,
              icon: const Icon(Icons.image),
              label: Text(widget.acceptConnectInput
                  ? '从相册选择二维码'
                  : translate('Load QR image')),
            ),
          const SafeArea(top: false, child: SizedBox(height: 16)),
        ]),
      );

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _subscription?.cancel();
    _controller?.dispose();
    _controller = null;
    super.dispose();
  }
}
