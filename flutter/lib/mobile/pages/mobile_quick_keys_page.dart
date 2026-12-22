// 横屏键盘面板「快捷键」tab 的编辑页（Android）。
//
// 入口：设置 → 安卓专属 → 横屏快捷键。列表读写本地 option
// [kTailDeskQuickKeysOption]（见 `mobile/widgets/quick_keys.dart`），
// 横屏面板 `LandscapeKeys` 的「快捷键」tab 读同一份配置。
//
// 规则：最多 [kTailDeskQuickKeysMax] 条；同名（大小写不敏感）不允许重复添加；
// 支持恢复默认（清空 option，回退到改造前的硬编码列表）。
import 'package:flutter/material.dart';

import '../../common.dart';
import '../../consts.dart';
import '../../desktop/ui/tokens.dart';
import '../../desktop/ui/widgets/common.dart';
import '../widgets/quick_keys.dart';

/// 打开编辑页（返回后由调用方重新读取配置即可）。
Future<void> openMobileQuickKeysPage(BuildContext context) {
  return Navigator.of(context).push<void>(
    MaterialPageRoute<void>(builder: (_) => const MobileQuickKeysPage()),
  );
}

class MobileQuickKeysPage extends StatefulWidget {
  const MobileQuickKeysPage({Key? key}) : super(key: key);

  @override
  State<MobileQuickKeysPage> createState() => _MobileQuickKeysPageState();
}

class _MobileQuickKeysPageState extends State<MobileQuickKeysPage> {
  late bool _mac;
  late List<String> _keys;

  @override
  void initState() {
    super.initState();
    _mac = gFFI.ffiModel.pi.platform == kPeerPlatformMacOS;
    _keys = List<String>.of(tailDeskLoadQuickKeys(mac: _mac));
  }

  Future<void> _persist() async {
    await tailDeskSaveQuickKeys(_keys);
  }

  Future<void> _add() async {
    if (_keys.length >= kTailDeskQuickKeysMax) {
      showToast('最多添加 $kTailDeskQuickKeysMax 条快捷键');
      return;
    }
    final combo = await showDialog<String>(
      context: context,
      builder: (_) => const _QuickKeyComboDialog(),
    );
    if (combo == null || !mounted) return;
    final normalized = tailDeskNormalizeQuickKey(combo);
    if (normalized == null) {
      showToast('请选择主键');
      return;
    }
    final name = tailDeskQuickKeyDisplayName(normalized, mac: _mac);
    if (_keys.any((key) => key.toLowerCase() == name.toLowerCase())) {
      showToast('已存在：$name');
      return;
    }
    if (_keys.length >= kTailDeskQuickKeysMax) {
      showToast('最多添加 $kTailDeskQuickKeysMax 条快捷键');
      return;
    }
    setState(() => _keys = [..._keys, name]);
    await _persist();
  }

  Future<void> _removeAt(int index) async {
    setState(() => _keys = [..._keys]..removeAt(index));
    await _persist();
  }

  Future<void> _reset() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        final p = TdPalette.of(ctx);
        return AlertDialog(
          backgroundColor: p.surface,
          title: Text('恢复默认快捷键？',
              style: TdFont.label
                  .copyWith(color: p.text, fontWeight: FontWeight.w600)),
          content: Text(
              '当前自定义的 ${_keys.length} 条快捷键会被替换成默认的 '
              '${tailDeskDefaultQuickKeys(mac: _mac).length} 条。',
              style: TdFont.desc.copyWith(color: p.text2)),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: Text('取消', style: TextStyle(color: p.text2)),
            ),
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: Text('恢复默认', style: TextStyle(color: p.danger)),
            ),
          ],
        );
      },
    );
    if (ok != true || !mounted) return;
    await tailDeskResetQuickKeys();
    setState(() {
      _keys = tailDeskDefaultQuickKeys(mac: _mac);
    });
    showToast('已恢复默认快捷键');
  }

  @override
  Widget build(BuildContext context) {
    final p = TdPalette.of(context);
    return Scaffold(
      backgroundColor: p.surface,
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _MobileQuickKeysHeader(onReset: _reset),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(
                    TdSpace.page, 14, TdSpace.page, 28),
                children: [
                  InfoBanner(
                    icon: Icons.info_outline_rounded,
                    text: '这些快捷键显示在手机横屏会话的「快捷键」键盘面板里，'
                        '点击即向对端发送组合键。最多 $kTailDeskQuickKeysMax 条。',
                  ),
                  const SizedBox(height: 14),
                  TdCard(
                    title: '快捷键（${_keys.length}/$kTailDeskQuickKeysMax）',
                    padding: EdgeInsets.zero,
                    child: _keys.isEmpty
                        ? const Padding(
                            padding: EdgeInsets.symmetric(vertical: 18),
                            child: TdEmptyState(
                              icon: Icons.keyboard_alt_outlined,
                              title: '还没有快捷键',
                              hint: '点下面的「添加」选择修饰键与主键。',
                            ),
                          )
                        : Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              for (var i = 0; i < _keys.length; i++) ...[
                                if (i > 0) const TdDivider(),
                                _keyRow(p, i, _keys[i]),
                              ],
                            ],
                          ),
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Expanded(
                        child: TdButton(
                          label: '添加',
                          icon: Icons.add_rounded,
                          onPressed: _add,
                        ),
                      ),
                      const SizedBox(width: 10),
                      TdButton(
                        label: '恢复默认',
                        variant: TdButtonVariant.secondary,
                        icon: Icons.restore_rounded,
                        onPressed: _reset,
                      ),
                    ],
                  ),
                  if (_keys.length >= kTailDeskQuickKeysMax) ...[
                    const SizedBox(height: 10),
                    Text(
                      '已达上限 $kTailDeskQuickKeysMax 条，删除一条后才能继续添加。',
                      style: TdFont.desc.copyWith(color: p.muted),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _keyRow(TdPalette p, int index, String key) {
    return Padding(
      padding: const EdgeInsets.symmetric(
          horizontal: TdSpace.rowL, vertical: TdSpace.rowV),
      child: Row(
        children: [
          Expanded(
            child: Text(key,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TdFont.label.copyWith(color: p.text)),
          ),
          IconButton(
            tooltip: '删除 $key',
            visualDensity: VisualDensity.compact,
            onPressed: () => _removeAt(index),
            icon: Icon(Icons.delete_outline_rounded, size: 20, color: p.danger),
          ),
        ],
      ),
    );
  }
}

class _MobileQuickKeysHeader extends StatelessWidget {
  final VoidCallback onReset;
  const _MobileQuickKeysHeader({required this.onReset});

  @override
  Widget build(BuildContext context) {
    final p = TdPalette.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          height: 50,
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Row(
            children: [
              IconButton(
                tooltip: '返回',
                onPressed: () => Navigator.of(context).maybePop(),
                icon: Icon(Icons.arrow_back_rounded, color: p.text2),
              ),
              const SizedBox(width: 2),
              Expanded(
                child: Text(
                  '横屏快捷键',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TdFont.panelTitle.copyWith(color: p.text),
                ),
              ),
              IconButton(
                tooltip: '恢复默认',
                onPressed: onReset,
                icon: Icon(Icons.restore_rounded, color: p.text2),
              ),
            ],
          ),
        ),
        Divider(height: 1, thickness: 1, color: p.line),
      ],
    );
  }
}

/// 组合键编辑器：修饰键多选（Ctrl / Alt / Shift / Win）+ 主键下拉。
class _QuickKeyComboDialog extends StatefulWidget {
  const _QuickKeyComboDialog({Key? key}) : super(key: key);

  @override
  State<_QuickKeyComboDialog> createState() => _QuickKeyComboDialogState();
}

class _QuickKeyComboDialogState extends State<_QuickKeyComboDialog> {
  final Set<String> _mods = {};
  String? _mainKey;

  String? get _combo {
    if (_mainKey == null) return null;
    return tailDeskNormalizeQuickKey([..._mods, _mainKey!].join('+'));
  }

  @override
  Widget build(BuildContext context) {
    final p = TdPalette.of(context);
    final combo = _combo;
    return AlertDialog(
      backgroundColor: p.surface,
      title: Text('添加快捷键',
          style: TdFont.label
              .copyWith(color: p.text, fontWeight: FontWeight.w600)),
      content: SizedBox(
        width: 340,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(vertical: 10),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: p.subtle,
                  borderRadius: BorderRadius.circular(TdSpace.ctrlRadius),
                  border: Border.all(color: p.line),
                ),
                child: Text(
                  combo ?? '请选择主键',
                  style: TdFont.label.copyWith(
                      color: combo == null ? p.muted : p.text,
                      fontWeight: FontWeight.w600),
                ),
              ),
              const SizedBox(height: 14),
              Text('修饰键（可多选）', style: TdFont.desc.copyWith(color: p.text2)),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final mod in kTailDeskQuickKeyModifiers)
                    _modChip(p, mod),
                ],
              ),
              const SizedBox(height: 14),
              Text('主键', style: TdFont.desc.copyWith(color: p.text2)),
              const SizedBox(height: 8),
              DropdownButtonFormField<String>(
                value: _mainKey,
                isExpanded: true,
                menuMaxHeight: 320,
                dropdownColor: p.surface,
                decoration: InputDecoration(
                  isDense: true,
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                  filled: true,
                  fillColor: p.subtle,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(TdSpace.ctrlRadius),
                    borderSide: BorderSide(color: p.line),
                  ),
                ),
                hint: Text('选择主键', style: TdFont.body.copyWith(color: p.muted)),
                items: [
                  for (final key in kTailDeskQuickKeyMainKeys)
                    DropdownMenuItem<String>(
                      value: key,
                      child: Text(
                        kTailDeskQuickKeyLabels[key] ?? key,
                        style: TdFont.body.copyWith(color: p.text),
                      ),
                    ),
                ],
                onChanged: (value) => setState(() => _mainKey = value),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text('取消', style: TextStyle(color: p.text2)),
        ),
        TdButton(
          label: '添加',
          height: 36,
          onPressed:
              combo == null ? null : () => Navigator.of(context).pop(combo),
        ),
      ],
    );
  }

  Widget _modChip(TdPalette p, String mod) {
    final selected = _mods.contains(mod);
    return FilterChip(
      label: Text(mod,
          style: TdFont.desc.copyWith(
              color: selected ? p.onAccent : p.text,
              fontWeight: FontWeight.w600)),
      selected: selected,
      showCheckmark: false,
      backgroundColor: p.subtle,
      selectedColor: p.accent,
      side: BorderSide(color: selected ? p.accentLine : p.line),
      shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(TdSpace.chipRadius)),
      onSelected: (value) => setState(() {
        if (value) {
          _mods.add(mod);
        } else {
          _mods.remove(mod);
        }
      }),
    );
  }
}
