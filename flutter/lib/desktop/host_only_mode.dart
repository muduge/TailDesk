import 'dart:io';

import 'package:taildesk/common.dart';
import 'package:taildesk/models/platform_model.dart' show bind;

/// 「仅被控」local option 的键名。
///
/// Rust 侧 `common::setup_host_only_portable()` 在进程启动时把这个 key 塞进
/// 内存里的 `OVERWRITE_LOCAL_SETTINGS`（**不落盘**），所以普通安装版读不到它，
/// 两种模式可以在同一台机器上共存。
const String kOptionHostOnly = 'host-only';

bool? _cached;

/// 当前进程是不是「仅被控」便携版。
///
/// 判定顺序（两条都用同一份规则，任一命中即视为仅被控）：
/// 1. local option `host-only`：Rust 侧按 exe 文件名判定后注入的内存态选项；
/// 2. 兜底：`Platform.resolvedExecutable` 的文件名里带 `_host` / `-host`，
///    例如 `taildesk_host.exe`（便携包、绿色目录里用的就是这个名字）。
///
/// 普通安装版（`taildesk.exe`）两条都为假，界面与行为完全不变。
bool get isHostOnlyMode => _cached ??= _detectHostOnlyMode();

bool _detectHostOnlyMode() {
  try {
    // 注意：不能用 mainGetLocalBoolOptionSync —— 它的 option2bool 对未知 key
    // 把空字符串当成 true（"'' is true"），会让普通安装版也误判成仅被控。
    // 这里直接比较原始值：只有 Rust 明确注入 'Y' 才算。
    if (bind.mainGetLocalOption(key: kOptionHostOnly) == 'Y') return true;
  } catch (_) {
    // Rust 侧尚未初始化时忽略，继续走文件名兜底。
  }
  try {
    final path = Platform.resolvedExecutable.replaceAll('\\', '/');
    final name = path.split('/').last.toLowerCase();
    return name.contains('_host') || name.contains('-host');
  } catch (_) {
    return false;
  }
}
