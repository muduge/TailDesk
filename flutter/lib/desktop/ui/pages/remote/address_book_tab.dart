import 'package:flutter/material.dart';
import 'package:taildesk/common.dart' hide Dialog;
import 'package:taildesk/common/taildesk_connect.dart';
import 'package:taildesk/common/taildesk_connect_target.dart';
import 'package:taildesk/desktop/cloud/taildesk_cloud_api.dart';
import 'package:taildesk/desktop/ui/pages/remote/account_dialog.dart';
import 'package:taildesk/desktop/ui/tokens.dart';
import 'package:taildesk/desktop/ui/widgets/common.dart';
import 'package:taildesk/desktop/ui/widgets/inputs.dart';

/// 设备列表卡里的「地址簿」tab。
///
/// 登录后从云端拉取地址簿；每一行复用 [DeviceListItem]，右侧「连接」沿用
/// 现有 [connectTailDeskInput]，device_id 不做额外格式校验（9 位 ID、
/// tc 地址、主机名都原样交给连接入口）。
class AddressBookTab extends StatefulWidget {
  const AddressBookTab({Key? key}) : super(key: key);

  @override
  State<AddressBookTab> createState() => _AddressBookTabState();
}

class _AddressBookTabState extends State<AddressBookTab> {
  TailDeskCloudApi get _api => TailDeskCloudApi.instance;

  List<CloudAddress> _items = const [];
  bool _loading = false;
  String _error = '';
  bool _busy = false;

  /// 每次发起请求自增，用来丢弃退出登录 / 切换账号后的过期响应。
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _api.addListener(_onAuthChanged);
    if (_api.isLoggedIn) {
      _load();
    }
  }

  @override
  void dispose() {
    _api.removeListener(_onAuthChanged);
    super.dispose();
  }

  void _onAuthChanged() {
    if (!mounted) return;
    if (_api.isLoggedIn) {
      _load();
    } else {
      _generation++;
      setState(() {
        _items = const [];
        _loading = false;
        _error = '';
      });
    }
  }

  // ------------------------------------------------------------ 数据

  Future<void> _load() async {
    if (!_api.isLoggedIn) {
      _generation++;
      if (mounted) {
        setState(() {
          _items = const [];
          _loading = false;
          _error = '';
        });
      }
      return;
    }
    final gen = ++_generation;
    setState(() {
      _loading = true;
      _error = '';
    });
    try {
      final items = await _api.loadAddressBook();
      if (!mounted || gen != _generation) return;
      setState(() {
        _items = items;
        _loading = false;
      });
    } on TailDeskCloudException catch (e) {
      if (!mounted || gen != _generation) return;
      setState(() {
        _loading = false;
        _error = _api.isLoggedIn ? e.message : '';
        if (!_api.isLoggedIn) _items = const [];
      });
    } catch (e) {
      if (!mounted || gen != _generation) return;
      setState(() {
        _loading = false;
        _error = '加载失败：$e';
      });
    }
  }

  // ------------------------------------------------------------ 动作

  Future<void> _connect(CloudAddress item) async {
    await connectTailDeskInput(context, item.deviceId);
  }

  Future<void> _addAddress() async {
    if (_busy || _loading) return;
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => const _AddAddressDialog(),
    );
    if (saved != true || !mounted) return;
    await _load();
  }

  Future<void> _delete(CloudAddress item) async {
    if (_busy) return;
    final title = item.name.trim().isEmpty ? item.deviceId : item.name.trim();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        final p = TdPalette.of(ctx);
        return AlertDialog(
          backgroundColor: p.surface,
          surfaceTintColor: Colors.transparent,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(color: p.line),
          ),
          titleTextStyle: TdFont.panelTitle.copyWith(color: p.text),
          contentTextStyle: TdFont.body.copyWith(color: p.text2),
          title: const Text('删除地址'),
          content: Text('确定从云端地址簿删除「$title」吗？'),
          actions: [
            TdButton(
              label: '取消',
              variant: TdButtonVariant.ghost,
              height: 36,
              onPressed: () => Navigator.pop(ctx, false),
            ),
            const SizedBox(width: 8),
            TdButton(
              label: '删除',
              variant: TdButtonVariant.danger,
              height: 36,
              onPressed: () => Navigator.pop(ctx, true),
            ),
          ],
        );
      },
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      await _api.deleteAddress(item.deviceId);
      if (!mounted) return;
      setState(() {
        _items = _items
            .where((e) => e.deviceId != item.deviceId)
            .toList(growable: false);
      });
      showToast('已删除');
    } on TailDeskCloudException catch (e) {
      if (mounted) {
        setState(() => _error = e.message);
        showToast(e.message);
      }
    } catch (e) {
      if (mounted) showToast('删除失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // ------------------------------------------------------------ 视图

  @override
  Widget build(BuildContext context) {
    final p = TdPalette.of(context);
    return AnimatedBuilder(
      animation: _api,
      builder: (context, _) {
        if (!_api.isLoggedIn) return _loggedOutView(p);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _toolbar(p),
            Expanded(child: _content(p)),
          ],
        );
      },
    );
  }

  Widget _loggedOutView(TdPalette p) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: TdEmptyState(
          icon: Icons.cloud_outlined,
          title: '登录后同步地址簿',
          hint: '云端账号可在多台设备间同步常用设备',
          action: TdButton(
            label: '登录 / 注册',
            icon: Icons.login,
            variant: TdButtonVariant.secondary,
            onPressed: () => showAccountDialog(context),
          ),
        ),
      ),
    );
  }

  Widget _toolbar(TdPalette p) {
    final count = _items.length;
    return Padding(
      padding: const EdgeInsets.fromLTRB(0, 10, 0, 8),
      child: Row(
        children: [
          Expanded(
            child: Text(
              count > 0 ? '云端地址簿 · $count 台设备' : '云端地址簿',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TdFont.desc.copyWith(color: p.muted),
            ),
          ),
          TdButton(
            label: '刷新',
            icon: Icons.refresh,
            variant: TdButtonVariant.ghost,
            height: 32,
            onPressed: (_loading || _busy) ? null : _load,
          ),
          const SizedBox(width: 4),
          TdButton(
            label: '添加',
            icon: Icons.add,
            variant: TdButtonVariant.secondary,
            height: 32,
            onPressed: (_loading || _busy) ? null : _addAddress,
          ),
        ],
      ),
    );
  }

  Widget _content(TdPalette p) {
    if (_loading && _items.isEmpty) {
      return Center(
        child: SizedBox(
          width: 22,
          height: 22,
          child: CircularProgressIndicator(strokeWidth: 2, color: p.accent),
        ),
      );
    }
    if (_error.isNotEmpty && _items.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: TdEmptyState(
            icon: Icons.cloud_off,
            title: '加载失败',
            hint: _error,
            action: TdButton(
              label: '重试',
              variant: TdButtonVariant.secondary,
              onPressed: _loading ? null : _load,
            ),
          ),
        ),
      );
    }
    if (_items.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: TdEmptyState(
            icon: Icons.contact_page_outlined,
            title: '地址簿还是空的',
            hint: '点击「添加」把常用设备存到云端',
            action: TdButton(
              label: '添加设备',
              icon: Icons.add,
              variant: TdButtonVariant.secondary,
              onPressed: (_loading || _busy) ? null : _addAddress,
            ),
          ),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_loading)
          LinearProgressIndicator(
            minHeight: 2,
            color: p.accent,
            backgroundColor: p.lineSoft,
          ),
        if (_error.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(0, 8, 0, 0),
            child: InfoBanner(
              text: _error,
              tone: TdTone.danger,
              icon: Icons.error_outline,
            ),
          ),
        Expanded(
          child: ListView.separated(
            padding: const EdgeInsets.symmetric(vertical: 4),
            itemCount: _items.length,
            separatorBuilder: (_, __) => const TdDivider(),
            itemBuilder: (context, index) => _row(_items[index], p),
          ),
        ),
      ],
    );
  }

  Widget _row(CloudAddress item, TdPalette p) {
    final title = item.name.trim().isEmpty ? item.deviceId : item.name;
    final row = Row(
      children: [
        Expanded(
          child: DeviceListItem(
            name: title,
            id: item.deviceId,
            onTap: () => _connect(item),
          ),
        ),
        TdButton(
          label: '连接',
          variant: TdButtonVariant.secondary,
          height: 32,
          onPressed: () => _connect(item),
        ),
        const SizedBox(width: 2),
        IconButton(
          tooltip: '删除',
          iconSize: 18,
          padding: EdgeInsets.zero,
          visualDensity: VisualDensity.compact,
          constraints: const BoxConstraints.tightFor(width: 34, height: 34),
          onPressed: _busy ? null : () => _delete(item),
          icon: Icon(Icons.delete_outline, color: p.muted),
        ),
        const SizedBox(width: 8),
      ],
    );
    if (item.server.trim().isEmpty) return row;
    return Tooltip(message: '服务器：${item.server.trim()}', child: row);
  }
}

/// 「添加」对话框：只填 device_id / name / server，不做格式校验。
class _AddAddressDialog extends StatefulWidget {
  const _AddAddressDialog({Key? key}) : super(key: key);

  @override
  State<_AddAddressDialog> createState() => _AddAddressDialogState();
}

class _AddAddressDialogState extends State<_AddAddressDialog> {
  final _idCtrl = TextEditingController();
  final _nameCtrl = TextEditingController();
  final _serverCtrl = TextEditingController();
  bool _saving = false;
  String _error = '';

  @override
  void dispose() {
    _idCtrl.dispose();
    _nameCtrl.dispose();
    _serverCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    final id = _idCtrl.text.trim();
    if (id.isEmpty) {
      setState(() => _error = '请填写连接地址');
      return;
    }
    // 与连接入口用同一个解析器：存进去的必须连得上。
    final parsed = parseTailDeskConnectInput(id);
    if (!parsed.ok) {
      setState(() => _error = '连接地址格式不对：请填 tc 地址、lan: 地址、IP 或 TAILDESK: 配对码');
      return;
    }
    setState(() {
      _saving = true;
      _error = '';
    });
    try {
      await TailDeskCloudApi.instance.saveAddress(CloudAddress(
        deviceId: id,
        name: _nameCtrl.text.trim(),
        server: _serverCtrl.text.trim(),
      ));
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } on TailDeskCloudException catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = e.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = '保存失败：$e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = TdPalette.of(context);
    return Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 400),
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(TdSpace.chipRadius),
            boxShadow: const [
              BoxShadow(
                  color: Color(0x260F172A), blurRadius: 24, offset: Offset(0, 8)),
              BoxShadow(
                  color: Color(0x140F172A), blurRadius: 6, offset: Offset(0, 2)),
            ],
          ),
          child: TdCard(
          title: '添加设备',
          flat: false,
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TdTextField(
                controller: _idCtrl,
                label: '连接地址',
                hint: 'tc 地址、lan: 地址、IP 或 TAILDESK: 配对码',
              ),
              const SizedBox(height: TdSpace.formGap),
              TdTextField(
                controller: _nameCtrl,
                label: '名称（可选）',
                hint: '例如：办公室电脑',
              ),
              const SizedBox(height: TdSpace.formGap),
              TdTextField(
                controller: _serverCtrl,
                label: '服务器（可选）',
                hint: '例如：host:port',
              ),
              const SizedBox(height: 18),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TdButton(
                    label: '取消',
                    variant: TdButtonVariant.ghost,
                    onPressed: _saving
                        ? null
                        : () => Navigator.of(context).pop(false),
                  ),
                  const SizedBox(width: 8),
                  TdButton(
                    label: _saving ? '保存中…' : '保存',
                    onPressed: _saving ? null : _save,
                  ),
                ],
              ),
              if (_error.isNotEmpty) ...[
                const SizedBox(height: 10),
                Text(
                  _error,
                  style: TdFont.small.copyWith(color: p.danger),
                ),
              ],
            ],
          ),
          ),
        ),
      ),
    );
  }
}
