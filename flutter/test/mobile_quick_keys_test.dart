import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:taildesk/common.dart';
import 'package:taildesk/consts.dart';
import 'package:taildesk/desktop/ui/tokens.dart';
import 'package:taildesk/desktop/ui/widgets/common.dart';
import 'package:taildesk/generated_bridge.dart';
import 'package:taildesk/mobile/pages/mobile_quick_keys_page.dart';
import 'package:taildesk/mobile/widgets/quick_keys.dart';
import 'package:taildesk/models/model.dart';
import 'package:taildesk/models/platform_model.dart';

/// 只实现本测试用到的 option 读写；其余 bridge 方法不需要。
class _Options extends Fake implements TaildeskImpl {
  _Options([Map<String, String>? initial]) : store = {...?initial};

  final Map<String, String> store;

  @override
  String translate(
          {required String name, required String locale, dynamic hint}) =>
      name;

  @override
  bool isOutgoingOnly({dynamic hint}) => false;

  @override
  bool isIncomingOnly({dynamic hint}) => false;

  @override
  String mainGetLocalOption({required String key, dynamic hint}) =>
      store[key] ?? '';

  @override
  String getLocalFlutterOption({required String k, dynamic hint}) =>
      store[k] ?? '';

  @override
  Future<void> mainSetLocalOption(
      {required String key, required String value, dynamic hint}) async {
    store[key] = value;
  }

  /// `initGlobalFFI()` 会拉起整套 model，它们各自读各种 option；
  /// 本测试不关心，统一返回空串/空集合，避免 Fake 抛 UnimplementedError。
  @override
  dynamic noSuchMethod(Invocation invocation) {
    final name = invocation.memberName.toString();
    if (name.contains('mainGet') ||
        name.contains('getLocal') ||
        name.contains('getByName')) {
      return '';
    }
    return super.noSuchMethod(invocation);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _Options options;

  setUp(() {
    options = _Options();
    platformFFI.setBindingForTesting(options);
  });

  group('默认快捷键', () {
    test('未配置时与改造前硬编码列表一致', () {
      expect(tailDeskLoadQuickKeys(mac: false), [
        'Ctrl+A',
        'Ctrl+C',
        'Ctrl+X',
        'Ctrl+V',
        'Ctrl+Z',
        'Ctrl+Y',
        'Ctrl+S',
        'Ctrl+F',
        'Alt+Tab',
        'Tab',
        'Escape',
        'Enter',
      ]);
    });

    test('mac 对端把 Ctrl 换成 Cmd', () {
      final keys = tailDeskLoadQuickKeys(mac: true);
      expect(keys, hasLength(12));
      expect(keys.first, 'Cmd+A');
      expect(keys.where((k) => k.contains('Ctrl')), isEmpty);
      expect(keys, containsAll(['Alt+Tab', 'Tab', 'Escape', 'Enter']));
    });

    test('已保存的列表优先，且按每行 4 个切行', () {
      options.store[kTailDeskQuickKeysOption] =
          '["Ctrl+A","Alt+Tab","Ctrl+Shift+S"]';
      final keys = tailDeskLoadQuickKeys(mac: false);
      expect(keys, ['Ctrl+A', 'Alt+Tab', 'Ctrl+Shift+S']);
      expect(tailDeskQuickKeyRows(keys), [
        ['Ctrl+A', 'Alt+Tab', 'Ctrl+Shift+S'],
      ]);
      expect(
          tailDeskQuickKeyRows([for (var i = 0; i < 7; i++) 'K$i']).length, 2);
    });

    test('损坏的配置回退默认；用户删光后的 [] 保持为空', () {
      options.store[kTailDeskQuickKeysOption] = '{not json';
      expect(tailDeskLoadQuickKeys(mac: false), hasLength(12));
      options.store[kTailDeskQuickKeysOption] = '[]';
      expect(tailDeskLoadQuickKeys(mac: false), isEmpty);
    });
  });

  group('组合键规范化', () {
    test('修饰键去重并按固定顺序排列', () {
      expect(tailDeskNormalizeQuickKey('shift+ctrl+a'), 'Ctrl+Shift+A');
      expect(tailDeskNormalizeQuickKey('Win+Ctrl+Alt+Shift+Escape'),
          'Ctrl+Alt+Shift+Win+Escape');
      expect(tailDeskNormalizeQuickKey('ctrl+ctrl+tab'), 'Ctrl+Tab');
    });

    test('没有主键 / 两个主键都拒绝', () {
      expect(tailDeskNormalizeQuickKey('Ctrl'), isNull);
      expect(tailDeskNormalizeQuickKey('Ctrl+A+B'), isNull);
      expect(tailDeskNormalizeQuickKey(''), isNull);
    });

    test('规范化会丢弃重复项并限制 16 条', () {
      final keys = tailDeskNormalizeQuickKeys(['Ctrl+A', 'ctrl+a', 'Ctrl+B'],
          mac: false);
      expect(keys, ['Ctrl+A', 'Ctrl+B']);
      final many = [
        for (var c = 65; c < 65 + 20; c++) 'Ctrl+${String.fromCharCode(c)}'
      ];
      expect(tailDeskNormalizeQuickKeys(many, mac: false),
          hasLength(kTailDeskQuickKeysMax));
    });

    test('Cmd 视作 Ctrl 的别名：存储与平台无关，mac 只影响显示', () async {
      expect(tailDeskNormalizeQuickKey('Cmd+A'), 'Ctrl+A');
      expect(tailDeskNormalizeQuickKey('⌘+Shift+Tab'), 'Ctrl+Shift+Tab');
      expect(tailDeskQuickKeyDisplayName('Ctrl+A', mac: true), 'Cmd+A');

      await tailDeskSaveQuickKeys(['Cmd+A']);
      expect(options.store[kTailDeskQuickKeysOption], '["Ctrl+A"]');
      expect(tailDeskLoadQuickKeys(mac: true), ['Cmd+A']);
      expect(tailDeskLoadQuickKeys(mac: false), ['Ctrl+A']);
    });
  });

  group('编辑页', () {
    Widget host(Widget child) => MaterialApp(
          theme: ThemeData(
              brightness: Brightness.dark, extensions: const [TdPalette.dark]),
          home: child,
        );

    setUp(() async {
      isTest = true;
      await initGlobalFFI();
      gFFI.ffiModel.pi.platform = kPeerPlatformWindows;
    });

    testWidgets('删除一条后落盘，列表随之缩短', (tester) async {
      await tester.pumpWidget(host(const MobileQuickKeysPage()));
      await tester.pumpAndSettle();
      expect(find.text('快捷键（12/16）'), findsOneWidget);
      expect(find.text('Ctrl+A'), findsOneWidget);

      await tester.tap(find.byTooltip('删除 Ctrl+A'));
      await tester.pumpAndSettle();

      expect(find.text('快捷键（11/16）'), findsOneWidget);
      expect(find.text('Ctrl+A'), findsNothing);
      expect(
          options.store[kTailDeskQuickKeysOption], isNot(contains('"Ctrl+A"')));
    });

    testWidgets('重复的快捷键被拒绝添加', (tester) async {
      options.store[kTailDeskQuickKeysOption] = '["Ctrl+A"]';
      await tester.pumpWidget(host(const MobileQuickKeysPage()));
      await tester.pumpAndSettle();
      expect(find.text('快捷键（1/16）'), findsOneWidget);

      await tester.tap(find.widgetWithText(TdButton, '添加'));
      await tester.pumpAndSettle();
      // 先选 Ctrl 修饰键，再选主键 A，组合出已存在的 Ctrl+A。
      await tester.tap(find.byType(FilterChip).first);
      await tester.pumpAndSettle();
      await tester.tap(find.byType(DropdownButtonFormField<String>));
      await tester.pumpAndSettle();
      await tester.tap(find
          .descendant(
              of: find.byType(DropdownMenuItem<String>),
              matching: find.text('A'))
          .last);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TdButton, '添加').last);
      await tester.pumpAndSettle();

      // 重复项被拒绝：列表不变，只弹提示。
      expect(find.byTooltip('删除 Ctrl+A'), findsOneWidget);
      expect(options.store[kTailDeskQuickKeysOption], '["Ctrl+A"]');
    });

    testWidgets('添加新的组合键后追加到末尾', (tester) async {
      options.store[kTailDeskQuickKeysOption] = '["Ctrl+A"]';
      await tester.pumpWidget(host(const MobileQuickKeysPage()));
      await tester.pumpAndSettle();

      await tester.tap(find.widgetWithText(TdButton, '添加'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(FilterChip).first);
      await tester.pumpAndSettle();
      await tester.tap(find.byType(DropdownButtonFormField<String>));
      await tester.pumpAndSettle();
      // 主键菜单很长，F1 在初始可见范围之外，先滚到它再点。
      await tester.dragUntilVisible(
        find.text('F1'),
        find.byType(Scrollable).last,
        const Offset(0, -60),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('F1').last);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TdButton, '添加').last);
      await tester.pumpAndSettle();

      expect(find.text('快捷键（2/16）'), findsOneWidget);
      expect(options.store[kTailDeskQuickKeysOption], '["Ctrl+A","Ctrl+F1"]');
    });

    testWidgets('恢复默认会清空自定义', (tester) async {
      options.store[kTailDeskQuickKeysOption] = '["Ctrl+A"]';
      await tester.pumpWidget(host(const MobileQuickKeysPage()));
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('恢复默认'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('恢复默认').last);
      await tester.pumpAndSettle();

      expect(find.text('快捷键（12/16）'), findsOneWidget);
      expect(options.store[kTailDeskQuickKeysOption], '');
    });
  });
}
