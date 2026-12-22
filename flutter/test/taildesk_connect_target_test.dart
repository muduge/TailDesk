import 'package:flutter_test/flutter_test.dart';
import 'package:taildesk/common/taildesk_connect_target.dart';
import 'package:taildesk/common/taildesk_short_id_format.dart';

void main() {
  test('typed direct addresses accept CGNAT, LAN, port, and IPv6', () {
    for (final input in [
      '100.64.0.8',
      '100.127.255.1',
      '192.168.1.20',
      '10.1.2.3',
      '100.64.12.9:21118',
      '192.168.0.4:21118',
      '10.2.3.4:21118',
    ]) {
      final target = parseTailDeskConnectInput(input);
      expect(target.ok, isTrue, reason: input);
      expect(target.kind, 'ip', reason: input);
      expect(target.id, input, reason: input);
    }

    final v6 = parseTailDeskConnectInput('[fd00::1]:21118');
    expect(v6.ok, isTrue);
    expect(v6.kind, 'ip');
    expect(v6.id, '[fd00::1]:21118');

    final bare = parseTailDeskConnectInput('fd12::abcd');
    expect(bare.ok, isTrue);
    expect(bare.kind, 'ip');
    expect(bare.id, 'fd12::abcd');

    final ula = parseTailDeskConnectInput('fd00::1');
    expect(ula.ok, isTrue);
    expect(ula.kind, 'ip');
    expect(ula.id, 'fd00::1');
  });

  test('typed direct addresses reject ipv6 forms the backend parser rejects', () {
    for (final input in ['::1', 'fd00::', '[fd00::1]', '2001:db8::']) {
      final target = parseTailDeskConnectInput(input);
      expect(target.ok, isFalse, reason: input);
      expect(target.kind, 'invalid', reason: input);
    }
  });

  test('9 位数字短 ID 可带空格 / 连字符，解析为 shortid 目标', () {
    for (final input in ['541579947', '541 579 947', ' 541-579-947 ']) {
      final target = parseTailDeskConnectInput(input);
      expect(target.ok, isTrue, reason: input);
      expect(target.kind, 'shortid', reason: input);
      expect(target.id, '541579947', reason: input);
    }
  });

  test('非 9 位数字 / tc 地址 / 配对码不会被误判为短 ID', () {
    for (final input in ['54157994', '5415799470', '541 579 94a']) {
      final target = parseTailDeskConnectInput(input);
      expect(target.ok, isFalse, reason: input);
    }
    final longAddress = 'tc${'a' * 46}';
    expect(parseTailDeskConnectInput(longAddress).kind, 'tc');
    expect(parseTailDeskConnectInput('192.168.1.20').kind, 'ip');
    expect(parseTailDeskConnectInput('lan:192.168.1.20:21118/ABCDEF').kind, 'lan');
  });

  test('短 ID 纯格式工具：提取与分组展示', () {
    expect(extractTailDeskShortId('541 579 947'), '541579947');
    expect(extractTailDeskShortId('541-579-947'), '541579947');
    expect(extractTailDeskShortId('54157994'), isNull);
    expect(extractTailDeskShortId('tc${'a' * 46}'), isNull);
    expect(formatTailDeskShortId('541579947'), '541 579 947');
    expect(formatTailDeskShortId('未分配'), '未分配');
    expect(formatTailDeskShortId('tc541579947'), 'tc541579947');
  });
}
