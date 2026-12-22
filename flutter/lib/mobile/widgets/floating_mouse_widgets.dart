// These floating mouse widgets are used to simulate a physical mouse
// when "mobile" -> "desktop" in mouse mode.
// This file does not contain whole mouse widgets, it only contains
// parts that help to control, such as wheel scroll and wheel button.

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/gestures.dart'
    show DeviceGestureSettings, DragStartBehavior;
import 'package:flutter/material.dart';
import 'session_side_toolbar.dart';

import 'package:taildesk/common.dart';
import 'package:taildesk/common/widgets/remote_input.dart';
import 'package:taildesk/consts.dart' show kTouchBasedDeviceKinds;
import 'package:taildesk/models/input_model.dart';
import 'package:taildesk/models/model.dart';
import 'package:taildesk/models/platform_model.dart';

import 'wheel_position.dart';

// Used for the wheel button and wheel scroll widgets
const double _kSpaceToHorizontalEdge = 25;
const double _wheelWidth = 50;
const double _wheelHeight = 162;
// Used for the left/right button widgets
const double _kSpaceToVerticalEdge = 15;
const double _kSpaceBetweenLeftRightButtons = 40;
const double _kLeftRightButtonWidth = 55;
const double _kLeftRightButtonHeight = 40;
const double _kBorderWidth = 1;
final Color _kDefaultBorderColor = Colors.white.withOpacity(0.7);
final Color _kDefaultColor = Colors.black.withOpacity(0.4);
final Color _kTapDownColor = Colors.blue.withOpacity(0.7);
final Color _kWidgetHighlightColor = Colors.white.withOpacity(0.9);

class FloatingMouseWidgets extends StatefulWidget {
  final FFI ffi;
  const FloatingMouseWidgets({
    super.key,
    required this.ffi,
  });

  @override
  State<FloatingMouseWidgets> createState() => _FloatingMouseWidgetsState();
}

class _FloatingMouseWidgetsState extends State<FloatingMouseWidgets> {
  InputModel get _inputModel => widget.ffi.inputModel;
  CursorModel get _cursorModel => widget.ffi.cursorModel;
  late final VirtualMouseMode _virtualMouseMode;

  @override
  void initState() {
    super.initState();
    _virtualMouseMode = widget.ffi.ffiModel.virtualMouseMode;
    _virtualMouseMode.addListener(_onVirtualMouseModeChanged);
    _cursorModel.blockEvents = false;
    isSpecialHoldDragActive = false;
  }

  void _onVirtualMouseModeChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  @override
  void dispose() {
    _virtualMouseMode.removeListener(_onVirtualMouseModeChanged);
    super.dispose();
    _cursorModel.blockEvents = false;
    isSpecialHoldDragActive = false;
  }

  Widget _mouseButton(MouseButtons button) {
    final middle = button == MouseButtons.wheel;
    return Semantics(
      label: middle
          ? '鼠标中键'
          : button == MouseButtons.left
              ? '鼠标左键'
              : '鼠标右键',
      child: Listener(
        onPointerDown: (e) {
          if (kTouchBasedDeviceKinds.contains(e.kind)) _inputModel.tapDown(button);
        },
        onPointerUp: (e) {
          if (kTouchBasedDeviceKinds.contains(e.kind)) _inputModel.tapUp(button);
        },
        onPointerCancel: (e) {
          if (kTouchBasedDeviceKinds.contains(e.kind)) _inputModel.tapUp(button);
        },
        child: Container(
          width: 48,
          height: 48,
          decoration: const BoxDecoration(
              color: Colors.black38, shape: BoxShape.circle),
          alignment: Alignment.center,
          child: Container(
            width: 21,
            height: 27,
            alignment: button == MouseButtons.left
                ? Alignment.topLeft
                : middle
                    ? Alignment.topCenter
                    : Alignment.topRight,
            padding: const EdgeInsets.all(2),
            decoration: BoxDecoration(
                color: Colors.white70,
                border: Border.all(width: 1.3),
                borderRadius: BorderRadius.circular(10)),
            child: Container(
                width: middle ? 3 : 7,
                height: 7,
                decoration: BoxDecoration(
                    color: const Color(0xff397af5),
                    borderRadius: BorderRadius.circular(3))),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final virtualMouseMode = _virtualMouseMode;
    if (!virtualMouseMode.showVirtualMouse) {
      return const Offstage();
    }
    final size = MediaQuery.sizeOf(context);
    if (size.width > size.height && size.height < 600) {
      if (View.of(context).viewInsets.bottom > 0) return const Offstage();
      return Stack(children: [
        Positioned(
          left: 0,
          right: 0,
          bottom: size.height * .22,
          child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            _mouseButton(MouseButtons.left),
            const SizedBox(width: 20),
            _mouseButton(MouseButtons.right),
          ]),
        ),
        Positioned(
          right: SessionSideToolbar.railWidth + kWheelTotalWidth + 24,
          top: 0,
          bottom: 0,
          child: Center(
              child: Row(mainAxisSize: MainAxisSize.min, children: [
            _mouseButton(MouseButtons.wheel),
          ])),
        ),
        // 横屏同样用可拖动的悬浮滚轮（竖屏那套 FloatingWheel），
        // 不再画旧的固定滚轮条——它不能拖动、也不保存位置。
        FloatingWheel(
          inputModel: _inputModel,
          cursorModel: _cursorModel,
        ),
      ]);
    }
    final tablet = size.shortestSide >= 600;
    final controls = Stack(
      children: [
        FloatingWheel(
          inputModel: _inputModel,
          cursorModel: _cursorModel,
          useCanvasSize: tablet,
        ),
        if (virtualMouseMode.showVirtualJoystick)
          VirtualJoystick(
            cursorModel: _cursorModel,
            inputModel: _inputModel,
          ),
        FloatingLeftRightButton(
          isLeft: true,
          inputModel: _inputModel,
          cursorModel: _cursorModel,
        ),
        FloatingLeftRightButton(
          isLeft: false,
          inputModel: _inputModel,
          cursorModel: _cursorModel,
        ),
      ],
    );
    if (!tablet) return controls;
    // 平板顶部工具栏和安全区占用的空间不属于远程画布。
    return LayoutBuilder(builder: (context, constraints) {
      return MediaQuery(
        data: MediaQuery.of(context).copyWith(size: constraints.biggest),
        child: controls,
      );
    });
  }
}

class FloatingWheel extends StatefulWidget {
  final InputModel inputModel;
  final CursorModel cursorModel;
  final bool useCanvasSize;
  const FloatingWheel({
    super.key,
    required this.inputModel,
    required this.cursorModel,
    this.useCanvasSize = false,
  });

  @override
  State<FloatingWheel> createState() => _FloatingWheelState();
}

class _FloatingWheelState extends State<FloatingWheel> {
  Offset _position = Offset.zero;
  bool _isInitialized = false;
  Rect? _lastBlockedRect;

  double _scrollRemainder = 0;
  double _thumbOffset = 0;
  bool _middleHeld = false;

  /// 正在拖动手柄（外圈）时的视觉反馈：整体半透明。
  bool _isDragging = false;

  /// 已落盘的归一化位置（0–1），用于横竖屏切换后按比例恢复。
  Offset? _savedNormalized;

  Size? _previousSize;

  Size get _wheelArea {
    final size = MediaQuery.sizeOf(context);
    if (widget.useCanvasSize || size.width <= size.height || size.height >= 600) {
      return size;
    }
    final view = View.of(context);
    final horizontal = (view.padding.left + view.padding.right) / view.devicePixelRatio;
    return Size(size.width - horizontal - SessionSideToolbar.railWidth,
        size.height - view.padding.bottom / view.devicePixelRatio);
  }

  InputModel get _inputModel => widget.inputModel;
  CursorModel get _cursorModel => widget.cursorModel;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _restoreOrResetPosition();
    });
  }

  /// 优先恢复上次拖动保存的位置（归一化后换算到当前尺寸并 clamp），
  /// 没有配置过则用原来的默认位置：贴右边缘、垂直居中。
  void _restoreOrResetPosition() {
    if (!mounted) return;
    final size = _wheelArea;
    final normalized = _savedNormalized ?? tailDeskLoadWheelPos();
    setState(() {
      _position = normalized == null
          ? tailDeskWheelClamp(
              // 默认位置沿用改造前滚轮本体的位置（贴右 25px、垂直居中），
              // 只是外面多了一圈拖动环，所以减去环宽。
              Offset(
                size.width -
                    kWheelWidth -
                    _kSpaceToHorizontalEdge -
                    kWheelDragRing,
                (size.height - kWheelHeight) / 2 - kWheelDragRing,
              ),
              size,
            )
          : tailDeskWheelFromNormalized(normalized, size);
      _isInitialized = true;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _updateBlockedRect();
    });
  }

  void _updateBlockedRect() {
    if (_lastBlockedRect != null) {
      _cursorModel.removeBlockedRect(_lastBlockedRect!);
    }
    final newRect = Rect.fromLTWH(_position.dx + kWheelDragRing,
        _position.dy + kWheelDragRing, _wheelWidth, _wheelHeight);
    _cursorModel.addBlockedRect(newRect);
    _lastBlockedRect = newRect;
  }

  @override
  void dispose() {
    if (_middleHeld) _inputModel.tapUp(MouseButtons.wheel);
    // 注意：这里不落盘——dispose 时 context 已不可用（取不到 MediaQuery），
    // 且横竖屏切换后的临时 clamp 位置不该覆盖用户原本的归一化位置。
    if (_lastBlockedRect != null) {
      _cursorModel.removeBlockedRect(_lastBlockedRect!);
    }
    super.dispose();
  }

  /// 拖动结束后保存位置：像素 → 归一化 0–1 → `"x,y"` 写 option。
  void _persistPosition() {
    if (!_isInitialized) return;
    final normalized =
        tailDeskWheelToNormalized(_position, _wheelArea);
    _savedNormalized = normalized;
    tailDeskSaveWheelPos(_position, _wheelArea);
  }

  void _onHandlePanStart(DragStartDetails details) {
    setState(() => _isDragging = true);
  }

  void _onHandlePanUpdate(DragUpdateDetails details) {
    final size = _wheelArea;
    final next = tailDeskWheelClamp(_position + details.delta, size);
    if (next == _position) return;
    setState(() => _position = next);
    _updateBlockedRect();
  }

  void _onHandlePanEnd([DragEndDetails? details]) {
    if (!_isDragging) return;
    setState(() => _isDragging = false);
    _persistPosition();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final size = _wheelArea;
    if (_isInitialized && _previousSize != size) {
      _restoreOrResetPosition();
    }
    _previousSize = size;
  }

  @override
  Widget build(BuildContext context) {
    if (!_isInitialized) {
      return Positioned(child: Offstage());
    }
    return Positioned(
      left: _position.dx,
      top: _position.dy,
      child: _buildWidget(context),
    );
  }

  /// 外圈拖动条：只有这圈 [kWheelDragRing] 宽的区域响应拖动，
  /// 滚轮本体只处理滚动和中键。
  Widget _buildDragHandle() {
    return GestureDetector(
      supportedDevices: kTouchBasedDeviceKinds,
      behavior: HitTestBehavior.opaque,
      onPanStart: _onHandlePanStart,
      onPanUpdate: _onHandlePanUpdate,
      onPanEnd: _onHandlePanEnd,
      onPanCancel: () => _onHandlePanEnd(),
      child: const ColoredBox(color: Colors.transparent),
    );
  }

  Widget _buildWidget(BuildContext context) {
    return AnimatedOpacity(
      // 拖动时轻微半透明，松手恢复。
      opacity: _isDragging ? 0.65 : 1.0,
      duration: const Duration(milliseconds: 120),
      child: Container(
        width: kWheelTotalWidth,
        height: kWheelTotalHeight,
        decoration: BoxDecoration(
          color: Colors.black.withOpacity(_isDragging ? 0.16 : 0.06),
          borderRadius:
              BorderRadius.circular(_wheelWidth * 0.5 + kWheelDragRing),
        ),
        // 边框用前景装饰画，不参与布局（否则会再吃掉 1px，把滚轮本体挤溢出）。
        foregroundDecoration: BoxDecoration(
          borderRadius:
              BorderRadius.circular(_wheelWidth * 0.5 + kWheelDragRing),
          border: Border.all(
              color: Colors.white.withOpacity(_isDragging ? 0.5 : 0.18),
              width: 1),
        ),
        child: Stack(
          children: [
            Positioned.fill(
              child: Padding(
                padding: const EdgeInsets.all(kWheelDragRing),
                // 小于一格的 12dp，避免短滑被识别为中键点击。
                child: MediaQuery(
                  data: MediaQuery.of(context).copyWith(
                    gestureSettings: const DeviceGestureSettings(touchSlop: 10),
                  ),
                  child: _buildBody(context),
                ),
              ),
            ),
            // 四条边各一条拖动条（中间留给滚轮本体）。
            Positioned(
                left: 0,
                top: 0,
                bottom: 0,
                width: kWheelDragRing,
                child: _buildDragHandle()),
            Positioned(
                right: 0,
                top: 0,
                bottom: 0,
                width: kWheelDragRing,
                child: _buildDragHandle()),
            Positioned(
                left: kWheelDragRing,
                right: kWheelDragRing,
                top: 0,
                height: kWheelDragRing,
                child: _buildDragHandle()),
            Positioned(
                left: kWheelDragRing,
                right: kWheelDragRing,
                bottom: 0,
                height: kWheelDragRing,
                child: _buildDragHandle()),
          ],
        ),
      ),
    );
  }

  void _roll(DragUpdateDetails details) {
    final dy = details.delta.dy;
    _scrollRemainder += dy;
    final steps = (_scrollRemainder / 12).truncate();
    _scrollRemainder -= steps * 12;
    for (var i = 0; i < steps.abs(); i++) {
      _inputModel.scroll(-steps.sign);
    }
    setState(() {
      _thumbOffset = (_thumbOffset + dy).clamp(-51.0, 51.0).toDouble();
    });
  }

  void _releaseWheel() {
    if (_middleHeld) _inputModel.tapUp(MouseButtons.wheel);
    setState(() {
      _middleHeld = false;
      _thumbOffset = 0;
      _scrollRemainder = 0;
    });
  }

  Widget _buildBody(BuildContext context) {
    return Semantics(
      label: '鼠标滚轮',
      hint: '上下滑动滚动，轻点中键，拖动外圈移位',
      onIncrease: () => _inputModel.scroll(1),
      onDecrease: () => _inputModel.scroll(-1),
      child: GestureDetector(
        supportedDevices: kTouchBasedDeviceKinds,
        behavior: HitTestBehavior.opaque,
        dragStartBehavior: DragStartBehavior.down,
        onVerticalDragUpdate: _roll,
        onVerticalDragEnd: (_) => _releaseWheel(),
        onVerticalDragCancel: _releaseWheel,
        onTap: () async {
          final input = _inputModel;
          await input.tapDown(MouseButtons.wheel);
          await input.tapUp(MouseButtons.wheel);
        },
        onLongPressStart: (_) {
          setState(() => _middleHeld = true);
          _inputModel.tapDown(MouseButtons.wheel);
        },
        onLongPressEnd: (_) => _releaseWheel(),
        onLongPressCancel: () {
          if (_middleHeld) _releaseWheel();
        },
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: _kDefaultColor,
            borderRadius: BorderRadius.circular(_wheelWidth / 2),
          ),
          child: Center(
            child: Transform.translate(
              offset: Offset(0, _thumbOffset),
              child: Container(
                width: 40,
                height: 54,
                decoration: BoxDecoration(
                  color: _middleHeld ? _kTapDownColor : const Color(0xffedf1f8),
                  borderRadius: BorderRadius.circular(15),
                  border: Border.all(color: const Color(0xff172034), width: 1.5),
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    for (final width in [12.0, 20.0, 20.0, 12.0])
                      Container(
                        width: width,
                        height: 3,
                        margin: const EdgeInsets.symmetric(vertical: 2),
                        color: _middleHeld ? Colors.white : const Color(0xff397af5),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class FloatingLeftRightButton extends StatefulWidget {
  final bool isLeft;
  final InputModel inputModel;
  final CursorModel cursorModel;
  const FloatingLeftRightButton(
      {super.key,
      required this.isLeft,
      required this.inputModel,
      required this.cursorModel});

  @override
  State<FloatingLeftRightButton> createState() =>
      _FloatingLeftRightButtonState();
}

class _FloatingLeftRightButtonState extends State<FloatingLeftRightButton> {
  Offset _position = Offset.zero;
  bool _isInitialized = false;
  bool _isDown = false;
  Object? _activePress;
  bool _remoteButtonDown = false;
  Rect? _lastBlockedRect;

  Orientation? _previousOrientation;
  Offset _preSavedPos = Offset.zero;

  // Gesture ambiguity resolution
  Timer? _tapDownTimer;
  final Duration _pressTimeout = const Duration(milliseconds: 200);
  bool _isDragging = false;

  bool get _isLeft => widget.isLeft;
  InputModel get _inputModel => widget.inputModel;
  CursorModel get _cursorModel => widget.cursorModel;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final currentOrientation = MediaQuery.of(context).orientation;
      _previousOrientation = currentOrientation;
      _resetPosition(currentOrientation);
    });
  }

  @override
  void dispose() {
    _activePress = null;
    if (_remoteButtonDown) {
      _remoteButtonDown = false;
      _inputModel.tapUp(_isLeft ? MouseButtons.left : MouseButtons.right);
    }
    if (_lastBlockedRect != null) {
      _cursorModel.removeBlockedRect(_lastBlockedRect!);
    }
    _tapDownTimer?.cancel();
    _trySavePosition();
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final currentOrientation = MediaQuery.of(context).orientation;
    if (_previousOrientation != currentOrientation ||
        !_fitsCanvas(_position, MediaQuery.sizeOf(context))) {
      _resetPosition(currentOrientation);
    }
    _previousOrientation = currentOrientation;
  }

  double _getOffsetX(double w) {
    if (_isLeft) {
      return (w - _kLeftRightButtonWidth * 2 - _kSpaceBetweenLeftRightButtons) *
          0.5;
    } else {
      return (w + _kSpaceBetweenLeftRightButtons) * 0.5;
    }
  }

  String _getPositionKey(Orientation ori) {
    final strLeftRight = _isLeft ? 'l' : 'r';
    final strOri = ori == Orientation.landscape ? 'l' : 'p';
    return '$strLeftRight$strOri-mouse-btn-pos';
  }

  static Offset? _loadPositionFromString(String s) {
    if (s.isEmpty) {
      return null;
    }
    try {
      final m = jsonDecode(s);
      return Offset(m['x'], m['y']);
    } catch (e) {
      debugPrintStack(label: 'Failed to load position "$s" $e');
      return null;
    }
  }

  void _trySavePosition() {
    if (_previousOrientation == null) return;
    if (((_position - _preSavedPos)).distanceSquared < 0.1) return;
    final pos = jsonEncode({
      'x': _position.dx,
      'y': _position.dy,
    });
    bind.setLocalFlutterOption(
        k: _getPositionKey(_previousOrientation!), v: pos);
    _preSavedPos = _position;
  }

  bool _fitsCanvas(Offset pos, Size size) =>
      pos.dx >= 0 && pos.dy >= 0 &&
      pos.dx + _kLeftRightButtonWidth <= size.width &&
      pos.dy + _kLeftRightButtonHeight <= size.height;

  void _restorePosition(Orientation ori) {
    final ps = bind.getLocalFlutterOption(k: _getPositionKey(ori));
    final pos = _loadPositionFromString(ps);
    final size = MediaQuery.sizeOf(context);
    if (pos == null || !_fitsCanvas(pos, size)) {
      _position = Offset(_getOffsetX(size.width),
          size.height - _kSpaceToVerticalEdge - _kLeftRightButtonHeight);
      if (pos != null) _preSavedPos = _position;
    } else {
      _position = pos;
      _preSavedPos = pos;
    }
  }

  void _resetPosition(Orientation ori) {
    setState(() {
      _restorePosition(ori);
      _isInitialized = true;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _updateBlockedRect();
    });
  }

  void _updateBlockedRect() {
    if (_lastBlockedRect != null) {
      _cursorModel.removeBlockedRect(_lastBlockedRect!);
    }
    final newRect = Rect.fromLTWH(_position.dx, _position.dy,
        _kLeftRightButtonWidth, _kLeftRightButtonHeight);
    _cursorModel.addBlockedRect(newRect);
    _lastBlockedRect = newRect;
  }

  void _onMoveUpdateDelta(Offset delta) {
    final context = this.context;
    final size = MediaQuery.of(context).size;
    Offset newPosition = _position + delta;
    double minX = _kSpaceToHorizontalEdge;
    double minY = _kSpaceToVerticalEdge;
    double maxX = size.width - _kLeftRightButtonWidth - _kSpaceToHorizontalEdge;
    double maxY = size.height - _kLeftRightButtonHeight - _kSpaceToVerticalEdge;
    newPosition = Offset(
      newPosition.dx.clamp(minX, maxX),
      newPosition.dy.clamp(minY, maxY),
    );
    final isPositionChanged = !(isDoubleEqual(newPosition.dx, _position.dx) &&
        isDoubleEqual(newPosition.dy, _position.dy));
    setState(() {
      _position = newPosition;
    });
    if (isPositionChanged) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _updateBlockedRect();
      });
    }
  }

  void _onBodyPointerMoveUpdate(PointerMoveEvent event) {
    if (!mounted || !kTouchBasedDeviceKinds.contains(event.kind)) return;
    _cursorModel.blockEvents = true;
    // If move, it's a drag, not a tap.
    _isDragging = true;
    // Cancel the timer to prevent it from being recognized as a tap/hold.
    _tapDownTimer?.cancel();
    _tapDownTimer = null;
    _onMoveUpdateDelta(event.delta);
  }

  Widget _buildButtonIcon() {
    final double w = _kLeftRightButtonWidth * 0.45;
    final double h = _kLeftRightButtonHeight * 0.75;
    final double borderRadius = w * 0.5;
    final double quarterCircleRadius = borderRadius * 0.9;
    return Stack(
      children: [
        Container(
          width: w,
          height: h,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(_kLeftRightButtonWidth * 0.225),
            color: Colors.white,
          ),
        ),
        Positioned(
          left: _isLeft ? quarterCircleRadius * 0.25 : null,
          right: _isLeft ? null : quarterCircleRadius * 0.25,
          top: quarterCircleRadius * 0.25,
          child: CustomPaint(
            size: Size(quarterCircleRadius * 2, quarterCircleRadius * 2),
            painter: _QuarterCirclePainter(
              color: _kDefaultColor,
              isLeft: _isLeft,
              radius: quarterCircleRadius,
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!_isInitialized) {
      return Positioned(child: Offstage());
    }
    return Positioned(
      left: _position.dx,
      top: _position.dy,
      // We can't use the GestureDetector here, because `onTapDown` may be
      // triggered sometimes when dragging.
      child: Listener(
        onPointerMove: _onBodyPointerMoveUpdate,
        onPointerDown: (event) async {
          if (!kTouchBasedDeviceKinds.contains(event.kind)) return;
          final press = Object();
          _activePress = press;
          _isDragging = false;
          setState(() {
            _isDown = true;
          });
          // Start a timer. If it fires, it's a hold.
          _tapDownTimer?.cancel();
          _tapDownTimer = Timer(_pressTimeout, () {
            isSpecialHoldDragActive = true;
            () async {
              await _cursorModel.syncCursorPosition();
              if (!mounted || !identical(_activePress, press)) return;
              _remoteButtonDown = true;
              await _inputModel
                  .tapDown(_isLeft ? MouseButtons.left : MouseButtons.right);
            }();
            _tapDownTimer = null;
          });
        },
        onPointerUp: (event) {
          if (!mounted || !kTouchBasedDeviceKinds.contains(event.kind)) return;
          _activePress = null;
          _cursorModel.blockEvents = false;
          setState(() {
            _isDown = false;
          });
          // If timer is active, it's a quick tap.
          if (_tapDownTimer != null) {
            _tapDownTimer!.cancel();
            _tapDownTimer = null;
            // Fire tap down and up quickly.
            _inputModel
                .tapDown(_isLeft ? MouseButtons.left : MouseButtons.right)
                .then(
                    (_) => Future.delayed(const Duration(milliseconds: 50), () {
                          _inputModel.tapUp(
                              _isLeft ? MouseButtons.left : MouseButtons.right);
                        }));
          } else {
            // If it's not a quick tap, it could be a hold or drag.
            if (_remoteButtonDown) {
              _remoteButtonDown = false;
              _inputModel
                  .tapUp(_isLeft ? MouseButtons.left : MouseButtons.right);
            }
          }

          if (_isDragging) {
            _trySavePosition();
          }
          isSpecialHoldDragActive = false;
        },
        onPointerCancel: (event) {
          if (!mounted || !kTouchBasedDeviceKinds.contains(event.kind)) return;
          _activePress = null;
          _cursorModel.blockEvents = false;
          setState(() {
            _isDown = false;
          });
          _tapDownTimer?.cancel();
          _tapDownTimer = null;
          if (_remoteButtonDown) {
            _remoteButtonDown = false;
            _inputModel.tapUp(_isLeft ? MouseButtons.left : MouseButtons.right);
          }
          isSpecialHoldDragActive = false;
          if (_isDragging) {
            _trySavePosition();
          }
        },
        child: Container(
          width: _kLeftRightButtonWidth,
          height: _kLeftRightButtonHeight,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: _kDefaultColor,
            border: Border.all(
                color: _isDown ? _kTapDownColor : _kDefaultBorderColor,
                width: _kBorderWidth),
            borderRadius: _isLeft
                ? BorderRadius.horizontal(
                    left: Radius.circular(_kLeftRightButtonHeight * 0.5))
                : BorderRadius.horizontal(
                    right: Radius.circular(_kLeftRightButtonHeight * 0.5)),
          ),
          child: _buildButtonIcon(),
        ),
      ),
    );
  }
}

class _QuarterCirclePainter extends CustomPainter {
  final Color color;
  final bool isLeft;
  final double radius;
  _QuarterCirclePainter(
      {required this.color, required this.isLeft, required this.radius});

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.fill;
    final rect = Rect.fromLTWH(0, 0, radius * 2, radius * 2);
    if (isLeft) {
      canvas.drawArc(rect, -pi, pi / 2, true, paint);
    } else {
      canvas.drawArc(rect, -pi / 2, pi / 2, true, paint);
    }
  }

  @override
  bool shouldRepaint(CustomPainter oldDelegate) => false;
}

// Virtual joystick can send either absolute movement (via updatePan)
// or relative movement (via sendMobileRelativeMouseMove) depending on the
// InputModel.relativeMouseMode setting.
class VirtualJoystick extends StatefulWidget {
  final CursorModel cursorModel;
  final InputModel inputModel;

  const VirtualJoystick({
    super.key,
    required this.cursorModel,
    required this.inputModel,
  });

  @override
  State<VirtualJoystick> createState() => _VirtualJoystickState();
}

class _VirtualJoystickState extends State<VirtualJoystick> {
  Offset _position = Offset.zero;
  bool _isInitialized = false;
  Offset _offset = Offset.zero;
  final double _joystickRadius = 50.0;
  final double _thumbRadius = 20.0;
  final double _moveStep = 3.0;
  final double _speed = 1.0;

  /// Scale factor for relative mouse movement sensitivity.
  /// Higher values result in faster cursor movement on the remote machine.
  static const double _kRelativeMouseScale = 3.0;

  // One-shot timer to detect a drag gesture
  Timer? _dragStartTimer;
  // Periodic timer for continuous movement
  Timer? _continuousMoveTimer;
  Size? _lastScreenSize;
  bool _isPressed = false;

  /// Check if relative mouse mode is enabled.
  bool get _useRelativeMouse => widget.inputModel.relativeMouseMode.value;

  @override
  void initState() {
    super.initState();
    widget.cursorModel.blockEvents = false;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _lastScreenSize = MediaQuery.of(context).size;
      _resetPosition();
    });
  }

  @override
  void dispose() {
    _stopSendEventTimer();
    widget.cursorModel.blockEvents = false;
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final currentScreenSize = MediaQuery.of(context).size;
    if (_lastScreenSize != null && _lastScreenSize != currentScreenSize) {
      _resetPosition();
    }
    _lastScreenSize = currentScreenSize;
  }

  void _resetPosition() {
    final size = MediaQuery.of(context).size;
    setState(() {
      _position = Offset(
        _kSpaceToHorizontalEdge + _joystickRadius,
        size.height * 0.5 + _joystickRadius * 1.5,
      );
      _isInitialized = true;
    });
  }

  Offset _offsetToPanDelta(Offset offset) {
    return Offset(
      offset.dx / _joystickRadius,
      offset.dy / _joystickRadius,
    );
  }

  /// Send movement delta to remote machine.
  /// Uses relative mouse mode if enabled, otherwise uses absolute updatePan.
  void _sendMovement(Offset delta) {
    if (_useRelativeMouse) {
      widget.inputModel.sendMobileRelativeMouseMove(
          delta.dx * _kRelativeMouseScale, delta.dy * _kRelativeMouseScale);
    } else {
      // In absolute mode, use cursorModel.updatePan which tracks position.
      widget.cursorModel.updatePan(delta, Offset.zero, false);
    }
  }

  void _stopSendEventTimer() {
    _dragStartTimer?.cancel();
    _continuousMoveTimer?.cancel();
    _dragStartTimer = null;
    _continuousMoveTimer = null;
  }

  @override
  Widget build(BuildContext context) {
    if (!_isInitialized) {
      return Positioned(child: Offstage());
    }
    return Positioned(
      left: _position.dx - _joystickRadius,
      top: _position.dy - _joystickRadius,
      child: GestureDetector(
        supportedDevices: kTouchBasedDeviceKinds,
        onPanStart: (details) {
          setState(() {
            _isPressed = true;
          });
          widget.cursorModel.blockEvents = true;
          _updateOffset(details.localPosition);

          // 1. Send a single, small pan event immediately for responsiveness.
          //    The movement is small for a gentle start.
          final initialDelta = _offsetToPanDelta(_offset);
          if (initialDelta.distance > 0) {
            _sendMovement(initialDelta);
          }

          // 2. Start a one-shot timer to check if the user is holding for a drag.
          _dragStartTimer?.cancel();
          _dragStartTimer = Timer(const Duration(milliseconds: 120), () {
            // 3. If the timer fires, it's a drag. Start the continuous movement timer.
            _continuousMoveTimer?.cancel();
            _continuousMoveTimer =
                periodic_immediate(const Duration(milliseconds: 20), () async {
              if (_offset != Offset.zero) {
                _sendMovement(_offsetToPanDelta(_offset) * _moveStep * _speed);
              }
            });
          });
        },
        onPanUpdate: (details) {
          _updateOffset(details.localPosition);
        },
        onPanEnd: (details) {
          setState(() {
            _offset = Offset.zero;
            _isPressed = false;
          });
          widget.cursorModel.blockEvents = false;

          // 4. Critical step: On pan end, cancel all timers.
          //    If it was a flick, this cancels the drag detection before it fires.
          //    If it was a drag, this stops the continuous movement.
          _stopSendEventTimer();
        },
        child: CustomPaint(
          size: Size(_joystickRadius * 2, _joystickRadius * 2),
          painter: _JoystickPainter(
              _offset, _joystickRadius, _thumbRadius, _isPressed),
        ),
      ),
    );
  }

  void _updateOffset(Offset localPosition) {
    final center = Offset(_joystickRadius, _joystickRadius);
    final offset = localPosition - center;
    final distance = offset.distance;

    if (distance <= _joystickRadius) {
      setState(() {
        _offset = offset;
      });
    } else {
      final clampedOffset = offset / distance * _joystickRadius;
      setState(() {
        _offset = clampedOffset;
      });
    }
  }
}

class _JoystickPainter extends CustomPainter {
  final Offset _offset;
  final double _joystickRadius;
  final double _thumbRadius;
  final bool _isPressed;

  _JoystickPainter(
      this._offset, this._joystickRadius, this._thumbRadius, this._isPressed);

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final joystickColor = _kDefaultColor;
    final borderColor = _isPressed ? _kTapDownColor : _kDefaultBorderColor;
    final thumbColor = _kWidgetHighlightColor;

    final joystickPaint = Paint()
      ..color = joystickColor
      ..style = PaintingStyle.fill;

    final borderPaint = Paint()
      ..color = borderColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;

    final thumbPaint = Paint()
      ..color = thumbColor
      ..style = PaintingStyle.fill;

    // Draw joystick base and border
    canvas.drawCircle(center, _joystickRadius, joystickPaint);
    canvas.drawCircle(center, _joystickRadius, borderPaint);

    // Draw thumb
    final thumbCenter = center + _offset;
    canvas.drawCircle(thumbCenter, _thumbRadius, thumbPaint);
  }

  @override
  bool shouldRepaint(covariant _JoystickPainter oldDelegate) {
    return oldDelegate._offset != _offset ||
        oldDelegate._isPressed != _isPressed;
  }
}
