import 'package:flutter/material.dart';
import 'package:taildesk/common.dart';
import 'package:taildesk/consts.dart';
import 'package:taildesk/models/platform_model.dart';
import 'package:taildesk/models/printer_model.dart';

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

Widget _tip(BuildContext context, String text, {bool error = false}) {
  return Padding(
    padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
    child: Align(
      alignment: Alignment.topLeft,
      child: Text(
        text,
        style: TdFont.body.copyWith(
          color: error
              ? TdPalette.of(context).danger
              : TdPalette.of(context).text2,
        ),
      ),
    ),
  );
}

/// 打印机：传出/传入打印任务（仅 Windows，且受 hide-remote-printer-settings 控制）。
class PrinterTab extends StatefulWidget {
  const PrinterTab({Key? key}) : super(key: key);

  @override
  State<PrinterTab> createState() => _PrinterTabState();
}

class _PrinterTabState extends State<PrinterTab> {
  String _failedMsg = '';

  void _refresh() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return _body([
      _outgoingCard(),
      _incomingCard(),
    ]);
  }

  // ------------------------------------------------------------ 传出打印任务

  Widget _outgoingCard() {
    final isSupportPrinterDriver =
        bind.mainGetCommonSync(key: 'is-support-printer-driver') == 'true';
    final installed = bind.mainIsInstalled();
    // `is-printer-installed` may fail, but it's rare case.
    final isPrinterInstalled =
        bind.mainGetCommonSync(key: 'is-printer-installed') == 'true';

    final children = <Widget>[];
    if (!isSupportPrinterDriver) {
      children.add(_tip(context, translate('printer-os-requirement-tip')));
    } else {
      if (!installed) {
        children.add(_tip(context,
            translate('printer-requires-installed-{$appName}-client-tip')));
      }
      if (installed && !isPrinterInstalled) {
        children.addAll(_installBlock());
      }
      if (installed && isPrinterInstalled) {
        children.add(_tip(context, translate('printer-{$appName}-ready-tip')));
      }
    }

    return TdCard(
      title: translate('Outgoing Print Jobs'),
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(height: 4),
          ...children,
        ],
      ),
    );
  }

  List<Widget> _installBlock() {
    platformFFI.registerEventHandler(
        'install-printer-res', 'install-printer-res', (evt) async {
      if (evt['success'] as bool) {
        _refresh();
      } else {
        if (mounted) {
          setState(() => _failedMsg = evt['msg'] as String);
        }
      }
    }, replace: true);
    return [
      if (_failedMsg.isEmpty)
        _tip(context, translate('printer-{$appName}-not-installed-tip')),
      if (_failedMsg.isNotEmpty) _tip(context, _failedMsg, error: true),
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 14),
        child: Align(
          alignment: Alignment.centerLeft,
          child: TdButton(
            label: translate('Install {$appName} Printer'),
            variant: TdButtonVariant.primary,
            onPressed: () {
              setState(() => _failedMsg = '');
              bind.mainSetCommon(key: 'install-printer', value: '');
            },
          ),
        ),
      ),
    ];
  }

  // ------------------------------------------------------------ 传入打印任务

  Widget _incomingCard() {
    final printerOptions = PrinterOptions.load();
    final action = printerOptions.action;
    final printerNames = printerOptions.printerNames;
    var selectedPrinter = printerOptions.printerName;
    if (printerNames.isNotEmpty && !printerNames.contains(selectedPrinter)) {
      selectedPrinter = printerNames.first;
    }

    return TdCard(
      title: translate('Incoming Print Jobs'),
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 14),
            child: Align(
              alignment: Alignment.centerLeft,
              child: TdSegmented<String>(
                options: [
                  (kValuePrinterIncomingJobDismiss, translate('Dismiss')),
                  (kValuePrinterIncomingJobDefault,
                      translate('use-the-default-printer-tip')),
                  (kValuePrinterIncomingJobSelected,
                      translate('use-the-selected-printer-tip')),
                ],
                value: action,
                onChanged: (value) async {
                  await bind.mainSetLocalOption(
                      key: kKeyPrinterIncomingJobAction, value: value);
                  _refresh();
                },
              ),
            ),
          ),
          if (printerNames.isNotEmpty) ...[
            const TdDivider(),
            SettingRow(
              label: translate('Printer'),
              control: TdDropdown<String>(
                items: [for (final name in printerNames) (name, name)],
                value: selectedPrinter,
                width: 260,
                enabled: action == kValuePrinterIncomingJobSelected,
                onChanged: (value) async {
                  await bind.mainSetLocalOption(
                      key: kKeyPrinterSelected, value: value);
                  _refresh();
                },
              ),
            ),
          ],
          const TdDivider(),
          TdSwitchRow(
            label: translate('auto-print-tip'),
            value: mainGetLocalBoolOptionSync(kKeyPrinterAllowAutoPrint),
            enabled: action != kValuePrinterIncomingJobDismiss &&
                !isOptionFixed(kKeyPrinterAllowAutoPrint),
            onChanged: (v) async {
              await mainSetLocalBoolOption(kKeyPrinterAllowAutoPrint, v);
              _refresh();
            },
          ),
        ],
      ),
    );
  }
}
