import 'package:flutter/foundation.dart';
import 'package:taildesk/common.dart';
import 'package:taildesk/common/widgets/dialog.dart';
import 'package:taildesk/models/platform_model.dart';

/// 设置页多个 tab 共享的 PIN 解锁闸状态。
///
/// 旧页里「直连 IP / 局域网发现」和安全项同处 `_SafetyState` 的同一把锁，
/// 重构拆 tab 后需要让「连接」和「安全与授权」共用同一个状态。
/// 安装态默认锁住，和旧 `_SafetyState.locked = bind.mainIsInstalled()` 一致。
ValueNotifier<bool> createSettingsLock() =>
    ValueNotifier<bool>(bind.mainIsInstalled());

/// 复用安全页原有的解锁流程（一字未改的校验逻辑）：
/// 有解锁 PIN 时走 PIN 对话框，否则走超级用户权限校验。
Future<void> unlockSettings(ValueNotifier<bool> lock) async {
  if (!lock.value) return;
  final unlockPin = bind.mainGetUnlockPin();
  if (unlockPin.isEmpty || isUnlockPinDisabled()) {
    final checked = await callMainCheckSuperUserPermission();
    if (checked) lock.value = false;
  } else {
    checkUnlockPinDialog(unlockPin, () => lock.value = false);
  }
}
