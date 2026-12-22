import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:taildesk/common/taildesk_device_bg.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('device preview refreshes only from a valid wallpaper thumbnail', () async {
    final cache = TailDeskDeviceBg.instance;
    final id = 'wallpaper_test_${DateTime.now().microsecondsSinceEpoch}';
    addTearDown(() => cache.remove(id));
    for (final width in [4, 8]) {
      final jpeg = img.encodeJpg(img.Image(width: width, height: 4));
      await cache.saveWallpaper(id, base64Encode(jpeg));
      await cache.saveWallpaper(id, base64Encode([1, 2, 3]));
      expect(await cache.readBytes(id), orderedEquals(jpeg));
    }
  }, skip: !Platform.isWindows);
}
