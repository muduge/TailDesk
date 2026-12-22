import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:taildesk/common.dart' show SessionID;
import 'package:taildesk/models/input_model.dart';
import 'package:taildesk/models/model.dart';
import 'package:uuid/uuid.dart';

class _Canvas extends Fake implements CanvasModel {
  @override
  double getAdjustY() => 0;
}

class _Session extends Fake implements FFI {
  @override
  String get id => '';
  @override
  final SessionID sessionId = const Uuid().v4obj();
  @override
  final CanvasModel canvasModel = _Canvas();
}

class _Input extends InputModel {
  _Input(FFI session) : super(WeakReference(session));

  @override
  bool get isViewOnly => false;
  @override
  bool get isViewCamera => false;

  final events = <Map<String, dynamic>>[];

  @override
  Map<String, dynamic>? handleMouse(Map<String, dynamic> evt, Offset offset,
      {bool onExit = false, bool moveCanvas = true, bool edgeScroll = false}) {
    events.add(evt);
    return evt;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('touch during a mouse drag does not swallow the button release', () {
    final input = _Input(_Session());
    addTearDown(input.disposeRelativeMouseMode);
    input.onPointDownImage(const PointerDownEvent(
        kind: PointerDeviceKind.mouse, buttons: kPrimaryMouseButton));
    input.onPointDownImage(const PointerDownEvent(kind: PointerDeviceKind.touch));
    input.onPointUpImage(const PointerUpEvent(kind: PointerDeviceKind.mouse));
    expect(input.events, [
      {'type': 'mousedown', 'buttons': kPrimaryMouseButton},
      {'type': 'mouseup', 'buttons': kPrimaryMouseButton},
    ]);
  });
}
