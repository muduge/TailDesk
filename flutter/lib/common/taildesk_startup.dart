import 'taildesk_control_env_stub.dart'
    if (dart.library.io) 'taildesk_control_env_io.dart';

const tailDeskTrayHostEnv = 'TAILDESK_TRAY_HOST';
const tailDeskControlCodeEnv = 'TAILDESK_CONTROL_CODE';

/// `1` is the only value that means this launch showed a tray icon.
/// Closing the main window then hides it. Any other value quits.
bool tailDeskTrayKeepsProcess(String trayHost) => trayHost == '1';

/// The install page is `kAppTypeMain` but does not handle
/// `on_url_scheme_received`. It must not own the Linux session-bus name or
/// the macOS `_url` socket, or a later plain launch hands off to it and exits
/// without opening a window.
bool tailDeskOwnsMainWindowUriServer(Iterable<String> bootArgs) =>
    !bootArgs.contains('--install');

class TailDeskStartup {
  static String? _target;
  static bool _clearControlCode = false;

  /// A non-empty staged [tailDeskControlCodeEnv] is the target, including over
  /// an inline `--control <code>`. In the native parser `--control -` reads
  /// stdin and `--control-file <path>` reads a file; `-` and the path are
  /// never code literals. Without a staged value those forms leave no target.
  ///
  /// [controlCode] is the value already read from the environment. Production
  /// leaves it null so the process environment is read instead.
  static void configure(List<String> arguments, {String? controlCode}) {
    final fromEnv = controlCode ?? readTailDeskControlCode(tailDeskControlCodeEnv);
    if (fromEnv != null && fromEnv.isNotEmpty) {
      _target = fromEnv;
      _clearControlCode = true;
      return;
    }
    _clearControlCode = false;
    if (_usesStagedControlCode(arguments)) {
      _target = null;
      return;
    }
    if (arguments.length == 2 && arguments.first == '--control') {
      _target = arguments[1];
      return;
    }
    _target = null;
  }

  static bool _usesStagedControlCode(List<String> arguments) {
    for (var i = 0; i < arguments.length; i++) {
      final arg = arguments[i];
      if (arg == '--control-file') return true;
      if (arg == '--control' &&
          i + 1 < arguments.length &&
          arguments[i + 1] == '-') {
        return true;
      }
    }
    return false;
  }

  static String? takeTarget() {
    final target = _target;
    _target = null;
    return target;
  }

  static void clearStagedControlCode(void Function(String key) clear) {
    if (!_clearControlCode) return;
    _clearControlCode = false;
    clear(tailDeskControlCodeEnv);
  }
}
