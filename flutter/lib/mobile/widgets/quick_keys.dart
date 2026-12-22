// 横屏键盘面板「快捷键」tab 的可配置列表。
//
// 存储：本地 option（`bind.mainGetLocalOption` / `bind.mainSetLocalOption`），
// key = [kTailDeskQuickKeysOption]，值是 JSON 数组字符串，例如：
//   ["Ctrl+A","Alt+Tab","Ctrl+Shift+S"]
//
// 未配置过（空串 / 解析失败 / 空数组）时回退到 [kTailDeskQuickKeysDefault]，
// 也就是改造前硬编码的那 12 个：Ctrl+A/C/V/X、Ctrl+Z/Y/S/F、Alt+Tab、Tab、
// Escape、Enter。mac 对端把 `Ctrl` 显示成 `Cmd`（默认列表同样替换）。
import 'dart:convert';

import 'package:taildesk/models/platform_model.dart';

/// 本地 option key。值 = JSON 数组字符串。
const kTailDeskQuickKeysOption = 'taildesk-mobile-quick-keys';

/// 最多允许的快捷键条数。
const kTailDeskQuickKeysMax = 16;

/// 组合键编辑器里的修饰键（顺序即拼接顺序）。
const kTailDeskQuickKeyModifiers = <String>['Ctrl', 'Alt', 'Shift', 'Win'];

/// 组合键编辑器里的主键候选（A–Z、0–9、F1–F12、Tab、Escape、Enter、Space、
/// Left/Right/Up/Down、Backspace、Delete）。
final List<String> kTailDeskQuickKeyMainKeys = <String>[
  for (var c = 65; c <= 90; c++) String.fromCharCode(c),
  for (var i = 0; i <= 9; i++) '$i',
  for (var i = 1; i <= 12; i++) 'F$i',
  'Tab',
  'Escape',
  'Enter',
  'Space',
  'Left',
  'Right',
  'Up',
  'Down',
  'Backspace',
  'Delete',
];

/// 默认快捷键（未配置过时使用）。
///
/// [mac] 为 true 时把 `Ctrl` 换成 `Cmd`——与改造前 `LandscapeKeys` 的行为一致。
List<String> tailDeskDefaultQuickKeys({required bool mac}) {
  final mod = mac ? 'Cmd' : 'Ctrl';
  return <String>[
    for (final row in ['ACXV', 'ZYSF'])
      for (final key in row.split('')) '$mod+$key',
    'Alt+Tab',
    'Tab',
    'Escape',
    'Enter',
  ];
}

/// 主键在按钮上显示用的短标签（与 `LandscapeKeys` 原有映射保持一致）。
const Map<String, String> kTailDeskQuickKeyLabels = {
  'Escape': 'Esc',
  'Back': '⌫',
  'Backspace': '⌫',
  'Delete': 'Del',
  'Space': '␣',
  'Left': '←',
  'Right': '→',
  'Up': '↑',
  'Down': '↓',
};

/// 把组合键规范化为 `修饰键+主键` 形式：
/// 修饰键按 [kTailDeskQuickKeyModifiers] 的顺序、各出现一次；主键去首尾空白，
/// 单字符统一大写。无法解析出主键时返回 null。
String? tailDeskNormalizeQuickKey(String combo) {
  final parts = <String>[];
  String? main;
  for (final raw in combo.split('+')) {
    final part = raw.trim();
    if (part.isEmpty) continue;
    final mod = _canonicalModifier(part);
    if (mod != null) {
      if (!parts.contains(mod)) parts.add(mod);
      continue;
    }
    if (main != null) return null; // 出现两个主键
    main = _canonicalMainKey(part);
  }
  if (main == null || main.isEmpty) return null;
  final ordered = [
    for (final m in kTailDeskQuickKeyModifiers)
      if (parts.contains(m)) m
  ];
  return [...ordered, main].join('+');
}

/// 修饰键别名归一：`Cmd` / `Command` / `⌘` 都归到 `Ctrl`（mac 对端只是显示
/// 成 Cmd），这样存进去的值与平台无关。
String? _canonicalModifier(String part) {
  switch (part.toLowerCase()) {
    case 'ctrl':
    case 'control':
    case 'cmd':
    case 'command':
      return 'Ctrl';
    case 'alt':
    case 'option':
      return 'Alt';
    case 'shift':
      return 'Shift';
    case 'win':
    case 'windows':
    case 'meta':
      return 'Win';
  }
  if (part == '⌘') return 'Ctrl';
  if (part == '⌥') return 'Alt';
  return null;
}

/// 主键规范化：单字符统一大写；命名键（Tab/Escape/...）按候选列表的大小写。
String _canonicalMainKey(String part) {
  if (part.length == 1) return part.toUpperCase();
  final lower = part.toLowerCase();
  for (final key in kTailDeskQuickKeyMainKeys) {
    if (key.toLowerCase() == lower) return key;
  }
  // 候选表里没有的键（例如用户手写 Back）保留原样，只去掉空白。
  return part;
}

/// 去掉无效项与重复项，并把每条规范化为显示名。
///
/// 同名（大小写不敏感）的只保留第一条；超过 [kTailDeskQuickKeysMax] 的部分丢弃。
List<String> tailDeskNormalizeQuickKeys(
  Iterable<String> combos, {
  required bool mac,
}) {
  final out = <String>[];
  final seen = <String>{};
  for (final combo in combos) {
    if (out.length >= kTailDeskQuickKeysMax) break;
    final norm = tailDeskNormalizeQuickKey(combo);
    if (norm == null) continue;
    final name = tailDeskQuickKeyDisplayName(norm, mac: mac);
    if (!seen.add(name.toLowerCase())) continue;
    out.add(name);
  }
  return out;
}

/// 把（规范化后的）组合键转成对端平台的显示名：mac 对端显示 `Cmd`。
String tailDeskQuickKeyDisplayName(String normalized, {required bool mac}) {
  if (!mac) return normalized;
  return normalized
      .split('+')
      .map((part) => part == 'Ctrl' ? 'Cmd' : part)
      .join('+');
}

/// 读取已保存的快捷键列表。
///
/// 未配置过（option 为空 / 不是合法 JSON 数组）时返回默认列表；
/// 用户把条目全删光后保存的是 `[]`，此时返回空列表（横屏面板会提示去设置页
/// 添加，不会偷偷变回默认）。
List<String> tailDeskLoadQuickKeys({required bool mac}) {
  final raw = bind.mainGetLocalOption(key: kTailDeskQuickKeysOption);
  if (raw.isEmpty) return tailDeskDefaultQuickKeys(mac: mac);
  Object? decoded;
  try {
    decoded = jsonDecode(raw);
  } catch (_) {
    return tailDeskDefaultQuickKeys(mac: mac);
  }
  if (decoded is! List) return tailDeskDefaultQuickKeys(mac: mac);
  return tailDeskNormalizeQuickKeys(decoded.whereType<String>(), mac: mac);
}

/// 保存快捷键列表（值写成 JSON 数组字符串）。
Future<void> tailDeskSaveQuickKeys(List<String> keys) {
  final normalized = tailDeskNormalizeQuickKeys(keys, mac: false);
  return bind.mainSetLocalOption(
      key: kTailDeskQuickKeysOption, value: jsonEncode(normalized));
}

/// 清空自定义（恢复默认）。
Future<void> tailDeskResetQuickKeys() {
  return bind.mainSetLocalOption(key: kTailDeskQuickKeysOption, value: '');
}

/// 把列表按每行最多 4 条拆成行，供 [LandscapeKeys] 的网格渲染使用。
///
/// 不足 4 条的最后一行按等分铺满（原有网格就是每行 4 个 Expanded）。
List<List<String>> tailDeskQuickKeyRows(List<String> keys, {int perRow = 4}) {
  final rows = <List<String>>[];
  for (var i = 0; i < keys.length; i += perRow) {
    rows.add(keys.sublist(i, (i + perRow).clamp(0, keys.length)));
  }
  return rows;
}
