import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:taildesk/common.dart';
import 'package:taildesk/generated_bridge.dart';
import 'package:taildesk/mobile/widgets/wheel_position.dart';
import 'package:taildesk/models/platform_model.dart';

class _Options extends Fake implements TaildeskImpl {
  _Options([Map<String, String>? initial]) : store = {...?initial};

  final Map<String, String> store;

  @override
  String mainGetLocalOption({required String key, dynamic hint}) =>
      store[key] ?? '';

  @override
  Future<void> mainSetLocalOption(
      {required String key, required String value, dynamic hint}) async {
    store[key] = value;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _Options options;

  setUp(() {
    options = _Options();
    platformFFI.setBindingForTesting(options);
  });

  const phonePortrait = Size(390, 844);
  const phoneLandscape = Size(844, 390);

  group('clamp', () {
    test('拖动到负坐标时贴左上角', () {
      expect(tailDeskWheelClamp(const Offset(-80, -30), phonePortrait),
          Offset.zero);
    });

    test('拖动超过右下边界时贴边，滚轮整体不出屏', () {
      final clamped =
          tailDeskWheelClamp(const Offset(9999, 9999), phonePortrait);
      expect(clamped.dx, phonePortrait.width - kWheelTotalWidth);
      expect(clamped.dy, phonePortrait.height - kWheelTotalHeight);
      expect(clamped.dx + kWheelTotalWidth, lessThanOrEqualTo(390));
      expect(clamped.dy + kWheelTotalHeight, lessThanOrEqualTo(844));
    });

    test('可视区比滚轮还小时返回左上角', () {
      expect(tailDeskWheelClamp(const Offset(50, 50), const Size(10, 10)),
          Offset.zero);
    });

    test('横竖屏切换后按归一化位置重新 clamp 回可视区', () {
      // 横屏时放在右下角，竖屏后换算结果仍在可视区内。
      final landscape =
          tailDeskWheelClamp(const Offset(9999, 9999), phoneLandscape);
      final normalized = tailDeskWheelToNormalized(landscape, phoneLandscape);
      final portrait = tailDeskWheelFromNormalized(normalized, phonePortrait);
      expect(portrait.dx, greaterThanOrEqualTo(0));
      expect(portrait.dy, greaterThanOrEqualTo(0));
      expect(portrait.dx + kWheelTotalWidth, lessThanOrEqualTo(390));
      expect(portrait.dy + kWheelTotalHeight, lessThanOrEqualTo(844));
    });
  });

  group('归一化编解码', () {
    test('像素 -> 归一化 -> 像素往返一致', () {
      const pos = Offset(120, 400);
      final normalized = tailDeskWheelToNormalized(pos, phonePortrait);
      expect(normalized.dx, closeTo(120 / 390, 1e-9));
      final back = tailDeskWheelFromNormalized(normalized, phonePortrait);
      expect(back.dx, closeTo(pos.dx, 1e-6));
      expect(back.dy, closeTo(pos.dy, 1e-6));
    });

    test('编码成 "x,y" 并去掉多余尾随 0', () {
      expect(tailDeskWheelEncode(const Offset(0.5, 1)), '0.5,1');
      expect(tailDeskWheelEncode(const Offset(0, 0)), '0,0');
      expect(tailDeskWheelEncode(const Offset(0.123456, 0.987654)),
          '0.1235,0.9877');
    });

    test('解码：合法值 / 越界 / 损坏 / 空串', () {
      expect(tailDeskWheelDecode('0.25,0.5'), const Offset(0.25, 0.5));
      expect(tailDeskWheelDecode(' 1 , 0 '), const Offset(1, 0));
      expect(tailDeskWheelDecode('1.5,0.5'), isNull);
      expect(tailDeskWheelDecode('abc,def'), isNull);
      expect(tailDeskWheelDecode('0.5'), isNull);
      expect(tailDeskWheelDecode(''), isNull);
    });
  });

  group('本地 option', () {
    test('保存后能读回（归一化存储）', () async {
      expect(tailDeskLoadWheelPos(), isNull);
      await tailDeskSaveWheelPos(const Offset(120, 400), phonePortrait);
      expect(options.store[kTailDeskWheelPosOption], '0.3077,0.4739');
      final restored = tailDeskLoadWheelPos();
      expect(restored, isNotNull);
      expect(restored!.dx, closeTo(120 / 390, 1e-3));
    });

    test('越界的位置写入前先 clamp', () async {
      await tailDeskSaveWheelPos(const Offset(-50, 9999), phonePortrait);
      final restored = tailDeskLoadWheelPos()!;
      expect(restored.dx, 0);
      // 垂直方向 clamp 到可视区底部：844 - 182 = 662。
      expect(restored.dy, closeTo(662 / 844, 1e-3));
      expect(options.store[kTailDeskWheelPosOption], '0,0.7844');
    });
  });
}
