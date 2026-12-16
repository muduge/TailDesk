import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:taildesk/common/taildesk_connect.dart';
import 'package:taildesk/common/taildesk_connect_target.dart';
import 'package:taildesk/common/widgets/taildesk_lan_peers_tab.dart';
import 'package:taildesk/generated_bridge.dart';
import 'package:taildesk/models/platform_model.dart';

class _LanTabBinding extends Fake implements TaildeskImpl {
  final Map<String, Map<String, String>> options = {};
  List<Map<String, dynamic>> peers = [];

  @override
  String translate(
          {required String name, required String locale, dynamic hint}) =>
      name;

  @override
  Future<String> mainGetOption({required String key, dynamic hint}) async =>
      jsonEncode(peers);

  @override
  Future<void> mainSetPeerOption(
      {required String id,
      required String key,
      required String value,
      dynamic hint}) async {
    options.putIfAbsent(id, () => {})[key] = value;
  }

  @override
  String mainGetLocalOption({required String key, dynamic hint}) => '';

  @override
  Future<void> mainSetLocalOption(
          {required String key, required String value, dynamic hint}) async {}
}

void main() {
  final binding = _LanTabBinding();

  setUp(() {
    platformFFI.setBindingForTesting(binding);
    binding.options.clear();
    binding.peers.clear();
  });

  testWidgets('LAN connect clears hide-recent',
      (tester) async {
    final address = 'lan:192.168.1.7:21118/${'ab' * 32}';
    binding.peers.add({
      'name': 'Desk',
      'ip': '192.168.1.7',
      'address': address,
      'protocol': 'taildesk',
    });
    await tester.pumpWidget(const MaterialApp(
        home: Scaffold(body: TailDeskLanPeersTab())));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey('taildesk-lan-connect-$address')));
    await tester.pump();
    await tester.pump();
    expect(binding.options[address]?['taildesk-hide-recent'], isEmpty);
    tester.takeException();
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('LAN list offers file transfer and hides terminal on Android', (tester) async {
    final desktop = 'lan:192.168.1.8:21118/${'cd' * 32}';
    final android = 'lan:192.168.1.9:21118/${'ef' * 32}';
    binding.peers.addAll([
      {
        'name': 'Desk',
        'ip': '192.168.1.8',
        'address': desktop,
        'protocol': 'taildesk',
        'platform': 'Linux',
      },
      {
        'name': 'Phone',
        'ip': '192.168.1.9',
        'address': android,
        'protocol': 'taildesk',
        'platform': 'Android',
      },
    ]);
    await tester.pumpWidget(const MaterialApp(
        home: Scaffold(body: TailDeskLanPeersTab())));
    await tester.pumpAndSettle();
    expect(find.byKey(ValueKey('taildesk-lan-file-$desktop')), findsOneWidget);
    expect(find.byKey(ValueKey('taildesk-lan-terminal-$desktop')), findsOneWidget);
    expect(find.byKey(ValueKey('taildesk-lan-file-$android')), findsOneWidget);
    expect(find.byKey(ValueKey('taildesk-lan-terminal-$android')), findsNothing);
    await tester.tap(find.byKey(ValueKey('taildesk-lan-terminal-$desktop')));
    await tester.pump();
    tester.takeException();
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('empty LAN list explains after searching', (tester) async {
    TailDeskLanDirectory.instance.devices = [];
    await tester.pumpWidget(const MaterialApp(
        home: Scaffold(body: TailDeskLanPeersTab())));
    await tester.pump();
    expect(find.text(kTailDeskSearching), findsOneWidget);
    expect(find.text(kTailDeskLanEmptyHint), findsNothing);
    expect(find.byKey(const ValueKey('taildesk-lan-search')), findsOneWidget);
    await tester.pump(const Duration(seconds: 10));
    expect(find.text(kTailDeskLanEmptyHint), findsOneWidget);
    expect(find.text(kTailDeskSearching), findsNothing);
    expect(find.byKey(const ValueKey('taildesk-lan-search')), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });
}
