import 'package:taildesk/common/taildesk_startup.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('an install launch does not own the main-window uri server', () {
    expect(tailDeskOwnsMainWindowUriServer(['--install']), isFalse);
    expect(tailDeskOwnsMainWindowUriServer(['--cm', '--install']), isFalse);
    expect(tailDeskOwnsMainWindowUriServer([]), isTrue);
    expect(tailDeskOwnsMainWindowUriServer(['--cm']), isTrue);
    expect(tailDeskOwnsMainWindowUriServer(['--server']), isTrue);
  });

  test('only an advertised tray host keeps the process on close', () {
    expect(tailDeskTrayKeepsProcess('1'), isTrue);
    for (final value in ['', '0', 'true', 'Y']) {
      expect(tailDeskTrayKeepsProcess(value), isFalse);
    }
  });

  test('startup target is preserved verbatim and consumed once', () {
    const target = 'TAILDESK:V:1;P:秘密 &?=;;';
    TailDeskStartup.configure(['--control', target]);
    expect(TailDeskStartup.takeTarget(), target);
    expect(TailDeskStartup.takeTarget(), isNull);
    TailDeskStartup.configure(['--control', '/tmp/配对 图.png']);
    expect(TailDeskStartup.takeTarget(), '/tmp/配对 图.png');
  });

  test('other launches clear pending targets', () {
    for (final arguments in <List<String>>[
      [],
      ['--host'],
      ['--control'],
      ['--control', 'one', 'two'],
      ['multi_window', '42', 'secret'],
    ]) {
      TailDeskStartup.configure(['--control', 'pending']);
      TailDeskStartup.configure(arguments);
      expect(TailDeskStartup.takeTarget(), isNull);
    }
  });

  test('a password-bearing code arrives out of band and is cleared', () {
    const secret = 'TAILDESK:V:1;P:dummy-secret;;';
    TailDeskStartup.configure(['--control', '-'], controlCode: secret);
    var cleared = '';
    TailDeskStartup.clearStagedControlCode((key) {
      cleared = key;
    });
    expect(cleared, tailDeskControlCodeEnv);
    expect(TailDeskStartup.takeTarget(), secret);
    TailDeskStartup.configure(['--control', '-']);
    expect(TailDeskStartup.takeTarget(), isNull);
    TailDeskStartup.configure(['--control-file', '/tmp/code.txt']);
    expect(TailDeskStartup.takeTarget(), isNull);
  });

  test('staged env wins over markers and an inline argv code', () {
    const secret = 'TAILDESK:V:1;P:dummy-secret;;';
    TailDeskStartup.configure(['--control', '-'], controlCode: secret);
    expect(TailDeskStartup.takeTarget(), secret);
    TailDeskStartup.configure(
      ['--control-file', '/tmp/code.txt'],
      controlCode: secret,
    );
    expect(TailDeskStartup.takeTarget(), secret);
    TailDeskStartup.configure(
      ['--control', 'TAILDESK:V:1;A:inline;;'],
      controlCode: secret,
    );
    expect(TailDeskStartup.takeTarget(), secret);
    TailDeskStartup.configure(['--control', '-']);
    expect(TailDeskStartup.takeTarget(), isNull);
    TailDeskStartup.configure(['--control-file', 'dummy-secret']);
    expect(TailDeskStartup.takeTarget(), isNull);
  });
}
