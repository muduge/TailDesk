import 'package:flutter_test/flutter_test.dart';
import 'package:taildesk/common/taildesk_connect.dart';
import 'package:taildesk/common/taildesk_connect_target.dart';
import 'package:taildesk/generated_bridge.dart';
import 'package:taildesk/models/platform_model.dart';

class _HistoryBinding extends Fake implements TaildeskImpl {
  final Map<String, String> hidden = {};
  var nativeHides = 0;
  var nativeOk = true;

  @override
  String mainGetLocalOption({required String key, dynamic hint}) => '';

  @override
  Future<void> mainSetLocalOption(
      {required String key, required String value, dynamic hint}) async {}

  @override
  Future<void> mainHideTaildeskRecentPeers({dynamic hint}) async {
    nativeHides++;
    if (!nativeOk) throw UnimplementedError('mainHideTaildeskRecentPeers');
  }

  @override
  Future<void> mainSetPeerOption(
      {required String id,
      required String key,
      required String value,
      dynamic hint}) async {
    if (key == kTailDeskHideRecent) hidden[id] = value;
  }
}

void main() {
  final binding = _HistoryBinding();

  setUp(() {
    platformFFI.setBindingForTesting(binding);
    binding.hidden.clear();
    binding.nativeHides = 0;
    binding.nativeOk = true;
  });

  test('clear history asks native code to mark every recent peer', () async {
    await clearTailDeskHistory(const ['only-loaded']);
    expect(binding.nativeHides, 1);
    expect(binding.hidden, isEmpty);
  });

  test('clear history marks unloaded ids when the native call is missing',
      () async {
    binding.nativeOk = false;
    await clearTailDeskHistory(const ['loaded', ' not-yet-loaded ', '']);
    expect(binding.hidden['loaded'], 'Y');
    expect(binding.hidden['not-yet-loaded'], 'Y');
    expect(binding.hidden.containsKey(''), isFalse);
    expect(binding.hidden.containsKey(' not-yet-loaded '), isFalse);
  });
}
