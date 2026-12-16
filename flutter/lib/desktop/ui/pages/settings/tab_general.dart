import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:taildesk/common.dart';
import 'package:taildesk/consts.dart';
import 'package:taildesk/desktop/pages/desktop_keyboard_shortcuts_page.dart';
import 'package:taildesk/models/platform_model.dart';
import 'package:taildesk/models/shortcut_model.dart';

import '../../tokens.dart';
import '../../widgets/common.dart';
import '../../widgets/inputs.dart';

const double _kContentWidth = 760.0;

/// 内容列：最多 760 宽、水平居中，外面套一层 SingleChildScrollView。
Widget _body(List<Widget> cards) {
  return SingleChildScrollView(
    padding: const EdgeInsets.fromLTRB(
        TdSpace.page, 24, TdSpace.page, 24),
    child: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: _kContentWidth),
        child: _cards(cards),
      ),
    ),
  );
}

bool _isEmptySection(Widget w) =>
    w is SizedBox &&
    w.child == null &&
    w.width == 0.0 &&
    w.height == 0.0;

/// 无框 section 之间用发丝线 + 留白分隔，不再堆叠卡片。
Widget _cards(List<Widget> cards) {
  final out = <Widget>[];
  for (final card in cards) {
    if (_isEmptySection(card)) continue;
    if (out.isNotEmpty) {
      out.add(const SizedBox(height: 16));
      out.add(const TdDivider());
      out.add(const SizedBox(height: 16));
    }
    out.add(card);
  }
  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    mainAxisSize: MainAxisSize.min,
    children: out,
  );
}

/// 卡内行之间用 TdDivider 分隔。
Widget _rows(List<Widget> rows) {
  final out = <Widget>[];
  for (var i = 0; i < rows.length; i++) {
    if (i > 0) out.add(const TdDivider());
    out.add(rows[i]);
  }
  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    mainAxisSize: MainAxisSize.min,
    children: out,
  );
}

/// 通用：主题、语言、开机自启、更新、界面行为、快捷键、剪贴板、电源。
class GeneralTab extends StatefulWidget {
  const GeneralTab({Key? key}) : super(key: key);

  @override
  State<GeneralTab> createState() => _GeneralTabState();
}

class _GeneralTabState extends State<GeneralTab> {
  final GlobalKey _minToolbarOptionKey = GlobalKey();

  @override
  Widget build(BuildContext context) {
    return _body([
      _themeCard(),
      _languageCard(),
      _otherCard(),
      _shortcutsCard(),
    ]);
  }

  // ---------------------------------------------------------------- 主题

  Widget _themeCard() {
    final current = MyTheme.getThemeModePreference().toShortString();
    final isOptFixed = isOptionFixed(kCommConfKeyTheme);
    return TdCard(
      title: translate('Theme'),
      child: TdSegmented<String>(
        options: [
          ('light', translate('Light')),
          ('dark', translate('Dark')),
          ('system', translate('Follow System')),
        ],
        value: current,
        onChanged: isOptFixed
            ? null
            : (value) async {
                await MyTheme.changeDarkMode(MyTheme.themeModeFromString(value));
                if (mounted) setState(() {});
              },
      ),
    );
  }

  // ---------------------------------------------------------------- 语言

  Widget _languageCard() {
    return TdCard(
      title: translate('Language'),
      child: futureBuilder(
        future: bind.mainGetLangs(),
        hasData: (res) {
          final keys = <String>[defaultOptionLang];
          final labels = <String>[translate('Follow System')];
          try {
            final langsList = jsonDecode(res.toString()) as List<dynamic>;
            for (final v in langsList) {
              final item = v as List<dynamic>;
              keys.add(item[0] as String);
              labels.add(item[1] as String);
            }
          } catch (e) {
            debugPrint('failed to parse langs, err=$e');
          }
          var currentKey =
              effectiveLangOption(bind.mainGetLocalOption(key: kCommConfKeyLang));
          if (!keys.contains(currentKey)) currentKey = keys.first;
          return TdDropdown<String>(
            items: [for (var i = 0; i < keys.length; i++) (keys[i], labels[i])],
            value: currentKey,
            width: 260,
            enabled: !isOptionFixed(kCommConfKeyLang),
            onChanged: (key) async {
              await bind.mainSetLocalOption(key: kCommConfKeyLang, value: key);
              if (isWeb) reloadCurrentWindow();
              if (!isWeb) reloadAllWindows();
              if (!isWeb) bind.mainChangeLanguage(lang: key);
            },
          );
        },
      ),
    );
  }

  // ------------------------------------------- 启动、更新、界面行为、电源

  Widget _otherCard() {
    final incomingOnly = bind.isIncomingOnly();
    final showAutoUpdate = (isWindows && bind.mainIsInstalled()) ||
        (isMacOS &&
            bind.mainIsInstalled() &&
            bind.mainIsInstalledDaemon(prompt: false));

    final rows = <Widget>[
      if (!isWeb)
        _optSwitch(
          label: translate('Start at login'),
          optionKey: kOptionAllowStartAtLogin,
          isServer: false,
        ),
      if (!isWeb && !incomingOnly)
        _optSwitch(
          label: translate('Confirm before closing multiple tabs'),
          optionKey: kOptionEnableConfirmClosingTabs,
          isServer: false,
        ),
      if (!incomingOnly)
        _optSwitch(
          label: translate('allow-remote-toolbar-docking-any-edge'),
          optionKey: kOptionAllowMultiEdgeToolbarDock,
          isServer: false,
          update: (_) {
            reloadAllWindows();
          },
        ),
      if (!isWeb && !incomingOnly)
        _optSwitch(
          label: translate('Open connection in new tab'),
          optionKey: kOptionOpenNewConnInTabs,
          isServer: false,
        ),
      if (!isWeb && !bind.isCustomClient())
        _optSwitch(
          label: translate('Check for software update on startup'),
          optionKey: kOptionEnableCheckUpdate,
          isServer: false,
        ),
      if (showAutoUpdate)
        _optSwitch(
          label: translate('Auto update'),
          optionKey: kOptionAllowAutoUpdate,
          isServer: true,
        ),
      if (!isWeb && !incomingOnly)
        _optSwitch(
          label: translate('Sync clipboard between sessions'),
          optionKey: kOptionAllowSyncClipboardBetweenSessions,
          isServer: false,
          tooltip: translate('sync-clipboard-between-sessions-tip'),
        ),
      if (!incomingOnly)
        _optSwitch(
          label: translate('keep-awake-during-outgoing-sessions-label'),
          optionKey: kOptionKeepAwakeDuringOutgoingSessions,
          isServer: false,
        ),
      _optSwitch(
        label: translate('Show monitor switch button on the main toolbar'),
        optionKey: kOptionAllowMonitorSwitchMainToolbar,
        isServer: false,
        update: (enabled) async {
          if (!enabled) {
            await mainSetLocalBoolOption(
                kOptionAllowMonitorSwitchMinToolbar, false);
          }
          if (mounted) setState(() {});
          reloadAllWindows();
          if (enabled) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              final ctx = _minToolbarOptionKey.currentContext;
              if (ctx != null) {
                Scrollable.ensureVisible(
                  ctx,
                  alignment: 0.5,
                  duration: const Duration(milliseconds: 250),
                  curve: Curves.easeInOut,
                );
              }
            });
          }
        },
      ),
      if (mainGetLocalBoolOptionSync(kOptionAllowMonitorSwitchMainToolbar))
        KeyedSubtree(
          key: _minToolbarOptionKey,
          child: _optSwitch(
            label: translate('Show on the minimized toolbar'),
            optionKey: kOptionAllowMonitorSwitchMinToolbar,
            isServer: false,
            update: (_) {
              reloadAllWindows();
            },
          ),
        ),
    ];

    if (rows.isEmpty) return const SizedBox.shrink();
    return TdCard(
      title: translate('Other'),
      padding: EdgeInsets.zero,
      child: _rows(rows),
    );
  }

  // ---------------------------------------------------------------- 快捷键

  Widget _shortcutsCard() {
    if (bind.isIncomingOnly()) return const SizedBox.shrink();
    final enabled = ShortcutModel.isEnabled();
    final rows = <Widget>[
      _optSwitch(
        label: translate('Enable keyboard shortcuts in remote session'),
        optionKey: kShortcutLocalConfigKey,
        isServer: false,
        optGetter: ShortcutModel.isEnabled,
        optSetter: (_, value) async {
          await ShortcutModel.setEnabled(value);
        },
      ),
      if (enabled) ...[
        _optSwitch(
          label: translate('Pass-through to remote'),
          optionKey: kShortcutLocalConfigKey,
          isServer: false,
          tooltip: translate('shortcut-passthrough-tip'),
          optGetter: ShortcutModel.isPassThrough,
          optSetter: (_, value) async {
            await ShortcutModel.setPassThrough(value);
          },
        ),
        SettingRow(
          label: translate('Configure shortcuts...'),
          control: Icon(Icons.chevron_right,
              size: 18, color: TdPalette.of(context).muted),
          onTap: () {
            Navigator.of(context).push(MaterialPageRoute(
              builder: (_) => const DesktopKeyboardShortcutsPage(),
            ));
          },
        ),
      ],
    ];
    return TdCard(
      title: translate('Keyboard shortcuts'),
      padding: EdgeInsets.zero,
      child: _rows(rows),
    );
  }

  // ---------------------------------------------------------------- 开关行

  /// 对应旧 `_OptionCheckBox`：同样的 getter/setter 分流、reverse、fakeValue
  /// 与 isOptionFixed 判定，只是外壳换成 TdSwitchRow。
  Widget _optSwitch({
    required String label,
    required String optionKey,
    bool isServer = true,
    bool reverse = false,
    bool enabled = true,
    bool? fakeValue,
    void Function(bool)? update,
    bool Function()? optGetter,
    Future<void> Function(String, bool)? optSetter,
    String? tooltip,
  }) {
    bool getOpt() => optGetter != null
        ? optGetter()
        : (isServer
            ? mainGetBoolOptionSync(optionKey)
            : mainGetLocalBoolOptionSync(optionKey));

    var value = getOpt();
    if (reverse) value = !value;
    if (fakeValue != null) {
      value = fakeValue;
      enabled = false;
    }

    final row = TdSwitchRow(
      label: label,
      value: value,
      enabled: enabled && !isOptionFixed(optionKey),
      onChanged: (v) async {
        var option = reverse ? !v : v;
        if (optSetter != null) {
          await optSetter(optionKey, option);
        } else if (isServer) {
          await mainSetBoolOption(optionKey, option);
        } else {
          await mainSetLocalBoolOption(optionKey, option);
        }
        final readOption = getOpt();
        if (mounted) setState(() {});
        update?.call(readOption);
      },
    );
    return tooltip == null ? row : Tooltip(message: tooltip, child: row);
  }
}
