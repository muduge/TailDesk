// 悬浮滚轮（[FloatingWheel]）的位置：纯函数 + 本地 option 读写。
//
// 存储：本地 option（`bind.mainGetLocalOption` / `bind.mainSetLocalOption`），
// key = [kTailDeskWheelPosOption]，值是 `"x,y"`。
//
// 坐标系：**归一化 0–1**（相对当前可视区宽/高，即 widget 左上角的比例）。
// 选归一化而不是像素，是因为手机横竖屏切换后可视区尺寸会变：
//   - 像素位置在横屏存的值换到竖屏会直接越界；
//   - 归一化位置在新尺寸下自动按比例缩放，再 clamp 一次即可，体感更稳。
import 'package:flutter/widgets.dart';

import 'package:taildesk/models/platform_model.dart';

/// 滚轮本体尺寸（与 `floating_mouse_widgets.dart` 的 `_wheelWidth/_wheelHeight`
/// 保持一致）。
const double kWheelWidth = 50;
const double kWheelHeight = 162;

/// 拖动环（外圈手柄）的宽度，滚轮本体四周各留这么宽的可拖区域。
const double kWheelDragRing = 10;

/// 滚轮整体（含拖动环）的尺寸。
const double kWheelTotalWidth = kWheelWidth + kWheelDragRing * 2;
const double kWheelTotalHeight = kWheelHeight + kWheelDragRing * 2;

/// 本地 option key。值 = `"x,y"`，归一化 0–1。
const kTailDeskWheelPosOption = 'taildesk-mobile-wheel-pos';

/// 把像素位置限制在可视区内（滚轮整体不出屏）。
///
/// 可视区比滚轮还小时返回左上角（宁可贴边也不越界）。
Offset tailDeskWheelClamp(Offset position, Size size) {
  final maxX = size.width - kWheelTotalWidth;
  final maxY = size.height - kWheelTotalHeight;
  return Offset(
    position.dx.clamp(0.0, maxX < 0 ? 0.0 : maxX).toDouble(),
    position.dy.clamp(0.0, maxY < 0 ? 0.0 : maxY).toDouble(),
  );
}

/// 把归一化位置（0–1）换算成像素并 clamp。
Offset tailDeskWheelFromNormalized(Offset normalized, Size size) {
  return tailDeskWheelClamp(
    Offset(normalized.dx * size.width, normalized.dy * size.height),
    size,
  );
}

/// 把像素位置换算成归一化 0–1 位置（先 clamp，保证落在可视区内）。
///
/// 可视区为 0 时返回 [Offset.zero]，避免除零。
Offset tailDeskWheelToNormalized(Offset position, Size size) {
  final clamped = tailDeskWheelClamp(position, size);
  if (size.width <= 0 || size.height <= 0) return Offset.zero;
  return Offset(
    (clamped.dx / size.width).clamp(0.0, 1.0).toDouble(),
    (clamped.dy / size.height).clamp(0.0, 1.0).toDouble(),
  );
}

/// 解析 `"x,y"`。非法 / 越界（不在 0–1）/ 空串返回 null。
Offset? tailDeskWheelDecode(String raw) {
  if (raw.isEmpty) return null;
  final parts = raw.split(',');
  if (parts.length != 2) return null;
  final x = double.tryParse(parts[0].trim());
  final y = double.tryParse(parts[1].trim());
  if (x == null || y == null) return null;
  if (x.isNaN || y.isNaN || x < 0 || x > 1 || y < 0 || y > 1) return null;
  return Offset(x, y);
}

/// 编码成 `"x,y"`（归一化，保留 4 位小数，避免写出一长串浮点尾巴）。
String tailDeskWheelEncode(Offset normalized) {
  String fmt(double v) {
    final clamped = v.clamp(0.0, 1.0).toDouble();
    final text = clamped.toStringAsFixed(4);
    // 去掉多余的尾随 0：0.5000 -> 0.5、1.0000 -> 1。
    return text
        .replaceFirst(RegExp(r'0+$'), '')
        .replaceFirst(RegExp(r'\.$'), '');
  }

  return '${fmt(normalized.dx)},${fmt(normalized.dy)}';
}

/// 读已保存的归一化位置；没配过 / 解析失败返回 null（调用方用默认位置）。
Offset? tailDeskLoadWheelPos() {
  return tailDeskWheelDecode(
      bind.mainGetLocalOption(key: kTailDeskWheelPosOption));
}

/// 保存位置（像素 → 归一化 → `"x,y"`）。
Future<void> tailDeskSaveWheelPos(Offset position, Size size) {
  return bind.mainSetLocalOption(
    key: kTailDeskWheelPosOption,
    value: tailDeskWheelEncode(tailDeskWheelToNormalized(position, size)),
  );
}
