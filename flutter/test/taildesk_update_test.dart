import 'package:flutter_test/flutter_test.dart';
import 'package:taildesk/desktop/cloud/taildesk_update.dart';

void main() {
  test('stable supersedes the same beta but never the reverse', () {
    expect(TailDeskUpdate.isNewer('v1.0.0', '1.0.0-beta.1+2047'), isTrue);
    expect(TailDeskUpdate.isNewer('1.0.0-beta.2', '1.0.0'), isFalse);
  });

  test('beta numbers sort numerically and builds are ignored', () {
    expect(TailDeskUpdate.isNewer('1.0.0-beta.10', '1.0.0-beta.2'), isTrue);
    expect(TailDeskUpdate.isNewer('1.0.0+100', '1.0.0+99'), isFalse);
    expect(TailDeskUpdate.isNewer('bad', '0.8.1'), isFalse);
  });
}
