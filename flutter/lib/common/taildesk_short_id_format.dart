// TailDesk 短 ID（9 位数字）的纯格式工具：不依赖 Flutter / 本地存储，便于单测。
//
// 形态：9 位纯数字；展示时按 3 位分组（`541 579 947`）；用户输入可带空格 / 连字符。
// 注意：这里只识别「整个输入恰好是 9 位数字（允许夹空格 / 连字符）」的形式，
// tc… 地址、TAILDESK: 配对码、IP / lan: 等一律返回 null，继续走原有连接逻辑。

const int kTailDeskShortIdLength = 9;

final RegExp _shortIdSeparators = RegExp(r'[\s\-]+');
final RegExp _shortIdDigits = RegExp(r'^[0-9]{9}$');

/// 从输入里提取 9 位短 ID（纯数字字符串）；不符合短 ID 形态返回 null。
String? extractTailDeskShortId(String raw) {
  final compact = raw.trim().replaceAll(_shortIdSeparators, '');
  if (!_shortIdDigits.hasMatch(compact)) return null;
  return compact;
}

/// 输入是否像一个 9 位短 ID（数字之间允许空格 / 连字符）。
bool looksLikeTailDeskShortId(String raw) =>
    extractTailDeskShortId(raw) != null;

/// 展示用分组：`541579947` → `541 579 947`。
/// 不是 9 位数字时原样返回，避免吞掉已有短 ID 或占位文案。
String formatTailDeskShortId(String shortId) {
  final digits = shortId.replaceAll(RegExp(r'[^0-9]'), '');
  if (digits.length != kTailDeskShortIdLength) return shortId;
  return '${digits.substring(0, 3)} ${digits.substring(3, 6)} ${digits.substring(6, 9)}';
}
