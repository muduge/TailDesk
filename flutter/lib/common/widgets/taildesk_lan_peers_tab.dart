import 'dart:async';

import 'package:flutter/material.dart';

import '../../common.dart';
import '../taildesk_connect.dart';
import 'id_text.dart';
import '../taildesk_connect_target.dart';
import 'taildesk_connect_field.dart';

class TailDeskLanPeersTab extends StatefulWidget {
  const TailDeskLanPeersTab({super.key});

  @override
  State<TailDeskLanPeersTab> createState() => _TailDeskLanPeersTabState();
}

class _TailDeskLanPeersTabState extends State<TailDeskLanPeersTab> {
  Timer? _emptyHintTimer;
  bool _emptyHint = false;

  @override
  void initState() {
    super.initState();
    final directory = TailDeskLanDirectory.instance;
    directory.addListener(_onLanDirectory);
    directory.retain();
    _syncEmptyHint(directory.devices.isEmpty);
  }

  @override
  void dispose() {
    _emptyHintTimer?.cancel();
    _emptyHintTimer = null;
    TailDeskLanDirectory.instance.removeListener(_onLanDirectory);
    TailDeskLanDirectory.instance.release();
    super.dispose();
  }

  void _onLanDirectory() {
    _syncEmptyHint(TailDeskLanDirectory.instance.devices.isEmpty);
  }

  void _syncEmptyHint(bool empty) {
    if (!empty) {
      _emptyHintTimer?.cancel();
      _emptyHintTimer = null;
      _emptyHint = false;
      return;
    }
    if (_emptyHint || _emptyHintTimer != null) return;
    _emptyHintTimer = Timer(const Duration(seconds: 10), () {
      _emptyHintTimer = null;
      if (!mounted) return;
      setState(() => _emptyHint = true);
    });
  }

  Future<void> _open(
    BuildContext context,
    TailDeskLanDevice device, {
    bool isFileTransfer = false,
    bool isTerminal = false,
  }) async {
    if (!device.encrypted) {
      await maybeShowTailDeskCompatHint(context);
    }
    if (!context.mounted) return;
    await connectTailDeskTarget(
      context,
      TailDeskConnectTarget(
        id: device.address,
        kind: 'lan',
      ),
      isFileTransfer: isFileTransfer,
      isTerminal: isTerminal,
    );
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: TailDeskLanDirectory.instance,
      builder: (context, _) {
        final devices = TailDeskLanDirectory.instance.devices;
        if (devices.isEmpty) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.radar,
                      key: const ValueKey('taildesk-lan-search'),
                      size: 36,
                      color: Theme.of(context).hintColor),
                  const SizedBox(height: 8),
                  Text(
                    translate(_emptyHint
                        ? kTailDeskLanEmptyHint
                        : kTailDeskSearching),
                    textAlign: TextAlign.center,
                  ),
                ],
              ),
            ),
          );
        }
        return ListView.builder(
          key: const ValueKey('taildesk-lan-list'),
          itemCount: devices.length,
          itemBuilder: (context, index) {
            final device = devices[index];
            return ListTile(
              key: ValueKey('taildesk-lan-${device.address}'),
              dense: true,
              title: device.name.isEmpty
                  ? IdText(device.ip)
                  : Text(device.name,
                      maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  IdText(device.ip),
                  const SizedBox(height: 4),
                  TailDeskSecurityChip(encrypted: device.encrypted),
                  Wrap(
                    spacing: 4,
                    children: [
                      TextButton(
                        key: ValueKey('taildesk-lan-connect-${device.address}'),
                        onPressed: () => _open(context, device),
                        child: Text(translate('Connect')),
                      ),
                      if (device.encrypted)
                        TextButton(
                          key: ValueKey('taildesk-lan-file-${device.address}'),
                          onPressed: () =>
                              _open(context, device, isFileTransfer: true),
                          child: Text(translate('Transfer file')),
                        ),
                      if (device.encrypted && device.showsTerminal)
                        TextButton(
                          key: ValueKey(
                              'taildesk-lan-terminal-${device.address}'),
                          onPressed: () =>
                              _open(context, device, isTerminal: true),
                          child: Text(translate('Terminal')),
                        ),
                    ],
                  ),
                ],
              ),
              isThreeLine: true,
            );
          },
        );
      },
    );
  }
}
