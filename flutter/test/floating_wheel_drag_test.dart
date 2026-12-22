// 悬浮滚轮可拖动：拖动外圈手柄改变位置、保存到本地 option、
// 越界时 clamp 回可视区、拖动时半透明、松手恢复；滚轮本体滑动滚动。
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:taildesk/generated_bridge.dart';
import 'package:taildesk/mobile/widgets/floating_mouse_widgets.dart';
import 'package:taildesk/mobile/widgets/wheel_position.dart';
import 'package:taildesk/models/input_model.dart';
import 'package:taildesk/models/model.dart';
import 'package:taildesk/models/platform_model.dart';

class _Options extends Fake implements TaildeskImpl {
  _Options([Map<String, String>? initial]) : store = {...?initial};

  final Map<String, String> store;

  @override
  String getLocalFlutterOption({required String k, dynamic hint}) =>
      store[k] ?? '';

  @override
  String mainGetLocalOption({required String key, dynamic hint}) =>
      store[key] ?? '';

  @override
  Future<void> mainSetLocalOption(
      {required String key, required String value, dynamic hint}) async {
    store[key] = value;
  }
}

class _Input extends Fake implements InputModel {
  final scrolled = <int>[];
  final taps = <String>[];

  @override
  Future<void> scroll(int y) async => scrolled.add(y);

  @override
  Future<void> tapDown(MouseButtons button) async => taps.add('down:$button');

  @override
  Future<void> tapUp(MouseButtons button) async => taps.add('up:$button');
}

class _Cursor extends Fake implements CursorModel {
  final rects = <Rect>[];

  @override
  void addBlockedRect(Rect rect) => rects.add(rect);

  @override
  void removeBlockedRect(Rect rect) => rects.remove(rect);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _Options options;
  late _Input input;
  late _Cursor cursor;

  setUp(() {
    options = _Options();
    input = _Input();
    cursor = _Cursor();
    platformFFI.setBindingForTesting(options);
  });

  Widget host(Size size) => MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(size: size),
          child: Scaffold(
            body: Stack(children: [
              FloatingWheel(inputModel: input, cursorModel: cursor),
            ]),
          ),
        ),
      );

  testWidgets('平板同方向缩窄时已保存的右键仍在画布内', (tester) async {
    options.store['rl-mouse-btn-pos'] = '{"x":1100.0,"y":720.0}';
    for (final size in [const Size(1200, 800), const Size(900, 620)]) {
      await tester.pumpWidget(MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(size: size),
          child: Stack(children: [
            FloatingLeftRightButton(
                isLeft: false, inputModel: input, cursorModel: cursor),
          ]),
        ),
      ));
      await tester.pumpAndSettle();
      final rect = tester.getRect(find.byType(FloatingLeftRightButton));
      expect(rect.right, lessThanOrEqualTo(size.width));
      expect(rect.bottom, lessThanOrEqualTo(size.height));
    }
  });

  testWidgets('横屏缩窄后滚轮仍避开右侧工具栏', (tester) async {
    options.store[kTailDeskWheelPosOption] = '0.99,0.99';
    for (final size in [const Size(800, 400), const Size(560, 320)]) {
      await tester.pumpWidget(host(size));
      await tester.pumpAndSettle();
      final rect = tester.getRect(find.byType(FloatingWheel));
      expect(rect.right, lessThanOrEqualTo(size.width - 68));
      expect(rect.bottom, lessThanOrEqualTo(size.height));
    }
  });

  /// 外圈手柄（拖动区）里的一点：widget 左上角往内 5px。
  Offset handlePoint(WidgetTester tester) =>
      tester.getTopLeft(find.byType(FloatingWheel)) + const Offset(5, 90);

  testWidgets('未配置时用原来的默认位置：贴右、垂直居中', (tester) async {
    await tester.pumpWidget(host(const Size(400, 800)));
    await tester.pumpAndSettle();
    final topLeft = tester.getTopLeft(find.byType(FloatingWheel));
    // 滚轮本体仍在「宽 - 滚轮宽 - 距右 25」、垂直居中，外面多一圈拖动环。
    expect(topLeft.dx + kWheelDragRing, 400 - 50 - 25);
    expect(topLeft.dy + kWheelDragRing, (800 - 162) / 2);
    expect(options.store[kTailDeskWheelPosOption], isNull);
    expect(cursor.rects, isNotEmpty);
  });

  testWidgets('拖动外圈改变位置，松手后落盘并可恢复', (tester) async {
    await tester.pumpWidget(host(const Size(400, 800)));
    await tester.pumpAndSettle();
    final before = tester.getTopLeft(find.byType(FloatingWheel));

    final gesture = await tester.startGesture(handlePoint(tester));
    await tester.pump(const Duration(milliseconds: 20));
    await gesture.moveBy(const Offset(-120, -200));
    await tester.pump();
    // 拖动中半透明。
    final opacity = tester
        .widget<AnimatedOpacity>(find.byType(AnimatedOpacity).first)
        .opacity;
    expect(opacity, lessThan(1.0));
    await gesture.up();
    await tester.pumpAndSettle();

    final after = tester.getTopLeft(find.byType(FloatingWheel));
    expect(after.dx, closeTo(before.dx - 120, 1));
    expect(after.dy, closeTo(before.dy - 200, 1));
    expect(options.store[kTailDeskWheelPosOption], isNotNull);
    expect(
        tester
            .widget<AnimatedOpacity>(find.byType(AnimatedOpacity).first)
            .opacity,
        1.0);

    // 重新进入会话（重建 widget）后位置恢复。
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(host(const Size(400, 800)));
    await tester.pumpAndSettle();
    final restored = tester.getTopLeft(find.byType(FloatingWheel));
    expect(restored.dx, closeTo(after.dx, 1));
    expect(restored.dy, closeTo(after.dy, 1));
  });

  testWidgets('拖出边界时 clamp 在可视区内', (tester) async {
    await tester.pumpWidget(host(const Size(400, 800)));
    await tester.pumpAndSettle();

    var gesture = await tester.startGesture(handlePoint(tester));
    await tester.pump(const Duration(milliseconds: 20));
    await gesture.moveBy(const Offset(-2000, -2000));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();

    var topLeft = tester.getTopLeft(find.byType(FloatingWheel));
    expect(topLeft, Offset.zero);

    gesture = await tester.startGesture(handlePoint(tester));
    await tester.pump(const Duration(milliseconds: 20));
    await gesture.moveBy(const Offset(2000, 2000));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();

    topLeft = tester.getTopLeft(find.byType(FloatingWheel));
    expect(topLeft.dx, 400 - kWheelTotalWidth);
    expect(topLeft.dy, 800 - kWheelTotalHeight);
  });

  testWidgets('上下滑动滚轮不会误发中键，松手停止', (tester) async {
    await tester.pumpWidget(host(const Size(400, 800)));
    await tester.pumpAndSettle();
    final gesture =
        await tester.startGesture(tester.getCenter(find.byType(FloatingWheel)));
    await gesture.moveBy(const Offset(0, -12));
    await tester.pump();
    expect(input.scrolled, [1]);
    await gesture.moveBy(const Offset(0, 60));
    await gesture.up();
    expect(input.scrolled.last, -1);
    final count = input.scrolled.length;
    await tester.pump(const Duration(seconds: 1));
    expect(input.scrolled, hasLength(count));
    expect(input.taps, isEmpty);
  });

  testWidgets('轻点滚轮只发送一次中键', (tester) async {
    await tester.pumpWidget(host(const Size(400, 800)));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(FloatingWheel));
    await tester.pump();
    expect(input.taps, ['down:${MouseButtons.wheel}', 'up:${MouseButtons.wheel}']);
    expect(input.scrolled, isEmpty);
  });

  testWidgets('外接鼠标首次点击不会同时触发虚拟中键', (tester) async {
    await tester.pumpWidget(host(const Size(400, 800)));
    await tester.pumpAndSettle();
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.down(tester.getCenter(find.byType(FloatingWheel)));
    await mouse.up();
    await tester.pump();
    expect(input.taps, isEmpty);
  });

  testWidgets('长按滚轮被系统取消后释放中键', (tester) async {
    await tester.pumpWidget(host(const Size(400, 800)));
    await tester.pumpAndSettle();
    final gesture =
        await tester.startGesture(tester.getCenter(find.byType(FloatingWheel)));
    await tester.pump(const Duration(milliseconds: 650));
    await gesture.cancel();
    await tester.pump();
    expect(input.taps, ['down:${MouseButtons.wheel}', 'up:${MouseButtons.wheel}']);
  });

  testWidgets('从滚轮本体拖拽不会移动滚轮（只认外圈手柄）', (tester) async {
    await tester.pumpWidget(host(const Size(400, 800)));
    await tester.pumpAndSettle();
    final topLeft = tester.getTopLeft(find.byType(FloatingWheel));

    final gesture = await tester.startGesture(
        topLeft + const Offset(kWheelDragRing + 25, kWheelDragRing + 90));
    await tester.pump(const Duration(milliseconds: 20));
    await gesture.moveBy(const Offset(-60, -60));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();

    expect(tester.getTopLeft(find.byType(FloatingWheel)), topLeft);
    expect(options.store[kTailDeskWheelPosOption], isNull);
  });
}
