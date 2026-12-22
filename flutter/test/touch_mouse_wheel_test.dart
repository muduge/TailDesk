import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:taildesk/mobile/widgets/floating_mouse.dart';
import 'package:taildesk/models/input_model.dart';

class _Input extends Fake implements InputModel {
  final events = <Object>[];

  @override
  Future<void> scroll(int y) async => events.add(y);

  @override
  Future<void> tapDown(MouseButtons button) async => events.add('down:$button');

  @override
  Future<void> tapUp(MouseButtons button) async => events.add('up:$button');
}

void main() {
  Future<Offset> showMouse(WidgetTester tester, _Input input) async {
    final key = GlobalKey();
    await tester.pumpWidget(MaterialApp(
      home: Center(
        child: SizedBox(
          width: 112,
          height: 120,
          child: MouseBody(mouseWidgetKey: key, scale: 1, inputModel: input),
        ),
      ),
    ));
    return tester.getTopLeft(find.byKey(key)) + const Offset(40, 30);
  }

  testWidgets('physical clicks do not trigger virtual buttons before hover',
      (tester) async {
    final input = _Input();
    final point = await showMouse(tester, input);
    for (final dx in [-24.0, 0.0, 24.0]) {
      final mouse = await tester.startGesture(point + Offset(dx, 0),
          kind: PointerDeviceKind.mouse);
      await mouse.up();
    }
    expect(input.events, isEmpty);
    await tester.tapAt(point + const Offset(-24, 0));
    expect(input.events, ['down:${MouseButtons.left}', 'up:${MouseButtons.left}']);
  });

  testWidgets('straight wheel swipes scroll without pressing the middle button',
      (tester) async {
    final input = _Input();
    final point = await showMouse(tester, input);
    final gesture = await tester.startGesture(point);
    await gesture.moveBy(const Offset(0, -24));
    await gesture.moveBy(const Offset(0, 12));
    await gesture.up();
    await tester.pump(const Duration(seconds: 1));
    expect(input.events, [1, 1, -1]);
  });

  testWidgets('hiding the touch mouse releases a held left button once',
      (tester) async {
    final input = _Input();
    final point = await showMouse(tester, input);
    final gesture = await tester.startGesture(point - const Offset(26, 0));
    await tester.pumpWidget(const SizedBox());
    await gesture.up();
    expect(input.events, ['down:${MouseButtons.left}', 'up:${MouseButtons.left}']);
  });

  testWidgets('middle click and cancelled hold both release the button',
      (tester) async {
    final input = _Input();
    final point = await showMouse(tester, input);
    await tester.tapAt(point);
    final gesture = await tester.startGesture(point);
    await tester.pump(const Duration(milliseconds: 400));
    await gesture.cancel();
    final click = ['down:${MouseButtons.wheel}', 'up:${MouseButtons.wheel}'];
    expect(input.events, [...click, ...click]);
  });
}
