import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:taildesk/generated_bridge.dart';
import 'package:taildesk/mobile/widgets/quick_keys.dart';
import 'package:taildesk/mobile/widgets/session_side_toolbar.dart';
import 'package:taildesk/models/platform_model.dart';

/// 只实现 option 读取；未配置，所以 `LandscapeKeys` 用默认列表。
class _Options extends Fake implements TaildeskImpl {
  @override
  String mainGetLocalOption({required String key, dynamic hint}) => '';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    platformFFI.setBindingForTesting(_Options());
  });

  Widget host(Widget child) => MaterialApp(
        home: Scaffold(
            body: Align(alignment: Alignment.bottomCenter, child: child)),
      );

  testWidgets('keyboard tabs stay visible while the IME retracts', (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 360));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(home: MediaQuery(
      data: const MediaQueryData(size: Size(800, 360), viewInsets: EdgeInsets.only(bottom: 210)),
      child: Scaffold(body: Align(
        alignment: Alignment.bottomCenter,
        child: LandscapeKeys(tab: 2, mac: false, onSelect: (_) {}, onKey: (_) {}),
      )),
    )));
    expect(tester.getTopLeft(find.text('电脑键盘')).dy, greaterThanOrEqualTo(0));
    expect(tester.getBottomLeft(find.byType(LandscapeKeys)).dy, lessThanOrEqualTo(150));
  });

  testWidgets('landscape controls fit and select remote keys', (tester) async {
    await tester.binding.setSurfaceSize(const Size(640, 320));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var tab = 0;
    var sent = '';
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Stack(children: [
      Positioned(
          right: 0,
          top: 0,
          bottom: 0,
          child: SessionSideToolbar(actions: [
            for (final label in ['操作', '键盘', '显示桌面', '所有窗口'])
              SessionSideAction(
                  icon: Icons.keyboard, label: label, onTap: () => sent = label)
          ])),
    ]))));
    await tester.tap(find.text('显示桌面'));
    expect(sent, '显示桌面');
    await tester.pumpWidget(host(StatefulBuilder(
        builder: (context, update) => LandscapeKeys(
              mac: false,
              tab: tab,
              onKey: (key) => sent = key,
              onSelect: (value) => update(() => tab = value),
            ))));
    await tester.tap(find.text('快捷键'));
    await tester.pump();
    // 默认列表来自 tailDeskDefaultQuickKeys（Ctrl+A/C/X/V、Ctrl+Z/Y/S/F、
    // Alt+Tab、Tab、Escape、Enter），每行 4 个。
    expect(find.text('Ctrl+C'), findsOneWidget);
    await tester.tap(find.text('Ctrl+C'));
    expect(sent, 'Ctrl+C');
    await tester.tap(find.text('电脑键盘'));
    await tester.pump();
    await tester.tap(find.text('F5'));
    expect(sent, 'F5');
    expect(tester.takeException(), isNull);
  });

  testWidgets('快捷键 tab 渲染用户配置（mac 显示 Cmd）', (tester) async {
    await tester.binding.setSurfaceSize(const Size(640, 320));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var sent = '';
    await tester.pumpWidget(host(LandscapeKeys(
      mac: true,
      tab: 1,
      quickKeys: const ['Cmd+Shift+S', 'Alt+Tab'],
      onKey: (key) => sent = key,
      onSelect: (_) {},
    )));
    await tester.pump();
    expect(find.text('Cmd+Shift+S'), findsOneWidget);
    expect(find.text('Alt+Tab'), findsOneWidget);
    // 默认列表里没被配置的项不再渲染。
    expect(find.text('Ctrl+C'), findsNothing);
    await tester.tap(find.text('Cmd+Shift+S'));
    expect(sent, 'Cmd+Shift+S');
    expect(tester.takeException(), isNull);
  });

  testWidgets('超过 12 条时可滚动，不溢出', (tester) async {
    await tester.binding.setSurfaceSize(const Size(640, 320));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final keys = tailDeskNormalizeQuickKeys(
        [for (var c = 65; c < 65 + 16; c++) 'Ctrl+${String.fromCharCode(c)}'],
        mac: false);
    expect(keys, hasLength(16));
    await tester.pumpWidget(host(LandscapeKeys(
      mac: false,
      tab: 1,
      quickKeys: keys,
      onKey: (_) {},
      onSelect: (_) {},
    )));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text('Ctrl+A'), findsOneWidget);
  });
}
