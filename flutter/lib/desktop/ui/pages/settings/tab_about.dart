import 'package:flutter/material.dart';
import 'package:taildesk/common.dart';
import 'package:taildesk/desktop/cloud/taildesk_update.dart';
import 'package:taildesk/models/platform_model.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../tokens.dart';
import '../../widgets/common.dart';

const double _kContentWidth = 760.0;
const String _kRestoreTokenKey = 'wayland-restore-token';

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

/// 关于页的 Wayland 区块是异步决定是否显示的，分隔线由它自己在有内容时带上。
Widget _cards(List<Widget> cards) {
  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    mainAxisSize: MainAxisSize.min,
    children: cards,
  );
}

/// 关于：版本 / 构建 / 许可 + Wayland 排障。
class AboutTab extends StatefulWidget {
  const AboutTab({Key? key}) : super(key: key);

  @override
  State<AboutTab> createState() => _AboutTabState();
}

class _AboutTabState extends State<AboutTab> {
  void _refresh() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    TailDeskUpdate.instance.addListener(_refresh);
  }

  @override
  void dispose() {
    TailDeskUpdate.instance.removeListener(_refresh);
    super.dispose();
  }

  /// 「软件更新」一行：显示当前检查状态 + 检查/下载按钮。
  Widget _updateRow(TdPalette p) {
    final up = TailDeskUpdate.instance;
    Widget control;
    String description;
    if (up.checking) {
      description = '正在检查更新…';
      control = SizedBox(
        width: 18,
        height: 18,
        child: CircularProgressIndicator(strokeWidth: 2, color: p.accentInk),
      );
    } else if (up.hasUpdate) {
      description = '发现新版本 v${up.latestVersion}';
      control = TdButton(
        label: '下载新版本',
        onPressed: () => launchUrl(Uri.parse(up.downloadUrl!),
            mode: LaunchMode.externalApplication),
      );
    } else {
      description = up.error ??
          (up.noReleaseForPlatform ? '当前平台暂未发布安装包' : '已是最新版本');
      control = TdButton(
        label: '检查更新',
        variant: TdButtonVariant.secondary,
        onPressed: () => TailDeskUpdate.instance.check(),
      );
    }
    return SettingRow(
      label: '软件更新',
      description: description,
      control: control,
    );
  }

  @override
  Widget build(BuildContext context) {
    return _body([
      _aboutCard(),
      // 旧页：`if (!isWeb) WaylandCard()`。
      if (!isWeb) _waylandCard(),
    ]);
  }

  // ------------------------------------------------------------ 版本 / 构建

  Widget _aboutCard() {
    final p = TdPalette.of(context);
    return futureBuilder(future: () async {
      final license = await bind.mainGetLicense();
      final version = await bind.mainGetVersion();
      final buildDate = await bind.mainGetBuildDate();
      return <String, dynamic>{
        'license': license,
        'version': version,
        'buildDate': buildDate,
      };
    }(), hasData: (data) {
      final map = data as Map<String, dynamic>;
      final license = map['license'].toString();
      final version = map['version'].toString();
      final buildDate = map['buildDate'].toString();
      return TdCard(
        title: translate('About TailDesk'),
        padding: EdgeInsets.zero,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            SettingRow(
              label: translate('Version'),
              control: SelectionArea(
                child: Text(version,
                    style: TdFont.idNum.copyWith(color: p.text)),
              ),
            ),
            const TdDivider(),
            SettingRow(
              label: translate('Build Date'),
              control: SelectionArea(
                child: Text(buildDate,
                    style: TdFont.idNum.copyWith(color: p.text2)),
              ),
            ),
            const TdDivider(),
            _updateRow(p),
            const TdDivider(),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 16),
              child: SelectionArea(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      'Copyright © ${DateTime.now().toString().substring(0, 4)} TailDesk contributors.\n'
                      'Based on RustDesk (AGPL-3.0), © Purslane Tech Pte. Ltd. and contributors.\n'
                      '$license',
                      style: TdFont.desc.copyWith(color: p.text2),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      translate('Slogan_tip'),
                      style: TdFont.label.copyWith(
                          color: p.text, fontWeight: FontWeight.w800),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      );
    });
  }

  // -------------------------------------------------------------- Wayland

  Widget _waylandCard() {
    return futureBuilder(
      future: bind.mainHandleWaylandScreencastRestoreToken(
          key: _kRestoreTokenKey, value: 'get'),
      hasData: (restoreToken) {
        final token = restoreToken?.toString() ?? '';
        if (token.isEmpty) return const SizedBox.shrink();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 16),
            const TdDivider(),
            const SizedBox(height: 16),
            TdCard(
              title: translate('Wayland'),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Tooltip(
                  message: translate('clear_Wayland_screen_selection_tip'),
                  child: TdButton(
                    label: translate('Clear Wayland screen selection'),
                    variant: TdButtonVariant.dangerOutline,
                    onPressed: _showConfirmClearWayland,
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  void _showConfirmClearWayland() {
    msgBoxCommon(
      gFFI.dialogManager,
      'Confirmation',
      Text(translate('confirm_clear_Wayland_screen_selection_tip')),
      [
        dialogButton('OK', onPressed: _clearWayland),
        dialogButton('Cancel',
            onPressed: () => gFFI.dialogManager.dismissAll()),
      ],
    );
  }

  Future<void> _clearWayland() async {
    final msg = await bind.mainHandleWaylandScreencastRestoreToken(
        key: _kRestoreTokenKey, value: 'clear');
    gFFI.dialogManager.dismissAll();
    if (msg.isNotEmpty) {
      msgBox(gFFI.sessionId, 'custom-nocancel', 'Error', msg, '',
          gFFI.dialogManager);
    } else {
      _refresh();
    }
  }
}
