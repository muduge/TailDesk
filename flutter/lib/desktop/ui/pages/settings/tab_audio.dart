import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:taildesk/common.dart';
import 'package:taildesk/common/widgets/audio_input.dart';
import 'package:taildesk/consts.dart';
import 'package:taildesk/models/platform_model.dart';
import 'package:url_launcher/url_launcher.dart';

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

/// 音频与录制：麦克风设备、自动录制（被控/主控）、保存路径。
class AudioTab extends StatefulWidget {
  const AudioTab({Key? key}) : super(key: key);

  @override
  State<AudioTab> createState() => _AudioTabState();
}

class _AudioTabState extends State<AudioTab> {
  void _refresh() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return _body([
      _micCard(),
      _recordCard(),
    ]);
  }

  // ------------------------------------------------------------ 麦克风设备

  Widget _micCard() {
    if (bind.isOutgoingOnly()) return const SizedBox.shrink();
    return AudioInput(
      isCm: false,
      isVoiceCall: false,
      builder: (devices, currentDevice, setDevice) {
        final value =
            devices.contains(currentDevice) ? currentDevice : devices.first;
        return TdCard(
          title: translate('Audio Input Device'),
          child: Align(
            alignment: Alignment.centerLeft,
            child: TdDropdown<String>(
              items: [for (final d in devices) (d, d)],
              value: value,
              width: 300,
              onChanged: (v) async {
                setDevice(v);
                _refresh();
              },
            ),
          ),
        );
      },
    );
  }

  // -------------------------------------------------------------- 录制

  Widget _recordCard() {
    final showRootDir = isWindows && bind.mainIsInstalled();
    return futureBuilder(future: () async {
      final userDir = bind.mainVideoSaveDirectory(root: false);
      final rootDir = showRootDir ? bind.mainVideoSaveDirectory(root: true) : '';
      final userDirExists = await Directory(userDir).exists();
      final rootDirExists =
          showRootDir ? await Directory(rootDir).exists() : false;
      return <String, dynamic>{
        'user_dir': userDir,
        'root_dir': rootDir,
        'user_dir_exists': userDirExists,
        'root_dir_exists': rootDirExists,
      };
    }(), hasData: (data) {
      final map = data as Map<String, dynamic>;
      final userDir = map['user_dir'] as String;
      final rootDir = map['root_dir'] as String;
      final rootDirExists = map['root_dir_exists'] as bool;
      final userDirExists = map['user_dir_exists'] as bool;

      final rows = <Widget>[
        if (!bind.isOutgoingOnly())
          TdSwitchRow(
            label: translate('Automatically record incoming sessions'),
            value: mainGetBoolOptionSync(kOptionAllowAutoRecordIncoming),
            enabled: !isOptionFixed(kOptionAllowAutoRecordIncoming),
            onChanged: (v) async {
              await mainSetBoolOption(kOptionAllowAutoRecordIncoming, v);
              _refresh();
            },
          ),
        if (!bind.isIncomingOnly())
          TdSwitchRow(
            label: translate('Automatically record outgoing sessions'),
            value: mainGetLocalBoolOptionSync(kOptionAllowAutoRecordOutgoing),
            enabled: !isOptionFixed(kOptionAllowAutoRecordOutgoing),
            onChanged: (v) async {
              await mainSetLocalBoolOption(kOptionAllowAutoRecordOutgoing, v);
              _refresh();
            },
          ),
        if (showRootDir && !bind.isOutgoingOnly())
          SettingRow(
            label: translate(
                bind.isIncomingOnly() ? 'Directory' : 'Incoming'),
            description: rootDir,
            control: Icon(Icons.folder_open,
                size: 17, color: TdPalette.of(context).muted),
            onTap: rootDirExists
                ? () {
                    launchUrl(Uri.file(rootDir));
                  }
                : null,
          ),
        if (!(showRootDir && bind.isIncomingOnly()))
          SettingRow(
            label: translate((showRootDir && !bind.isOutgoingOnly())
                ? 'Outgoing'
                : 'Directory'),
            description: userDir,
            control: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (userDirExists)
                  TdButton(
                    label: translate('Open'),
                    variant: TdButtonVariant.ghost,
                    onPressed: () {
                      launchUrl(Uri.file(userDir));
                    },
                  ),
                TdButton(
                  label: translate('Change'),
                  variant: TdButtonVariant.secondary,
                  onPressed: isOptionFixed(kOptionVideoSaveDirectory)
                      ? null
                      : () async {
                          String? initialDirectory;
                          if (await Directory.fromUri(Uri.directory(userDir))
                              .exists()) {
                            initialDirectory = userDir;
                          }
                          final selectedDirectory = await FilePicker.platform
                              .getDirectoryPath(
                                  initialDirectory: initialDirectory);
                          if (selectedDirectory != null) {
                            await bind.mainSetLocalOption(
                                key: kOptionVideoSaveDirectory,
                                value: selectedDirectory);
                            _refresh();
                          }
                        },
                ),
              ],
            ),
          ),
      ];

      if (rows.isEmpty) return const SizedBox.shrink();
      return TdCard(
        title: translate('Recording'),
        padding: EdgeInsets.zero,
        child: _rows(rows),
      );
    });
  }
}
