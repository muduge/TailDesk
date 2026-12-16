import 'package:flutter/foundation.dart';
import 'package:taildesk/desktop/ui/widgets/common.dart';

/// 全应用共享的「本机被控状态」。
///
/// 被控页（HostPage）每秒轮询后把当前状态写进来；远程控制页等其它页只读。
/// 这样侧栏不同页上的状态胶囊都显示同一份状态（之前远程控制页是启动时读一次
/// 连接地址自己算的，地址晚到就一直是「未共享」，和被控页的「正在共享」对不上）。
class TailDeskHostStatus {
  TailDeskHostStatus._();

  /// (文案, tone)。label 为空表示还没拿到状态。tone 用 TdTone 的 int 常量。
  static final ValueNotifier<(String, int)> current =
      ValueNotifier<(String, int)>(('', TdTone.offline));

  static void set(String label, int tone) {
    final cur = current.value;
    if (cur.$1 == label && cur.$2 == tone) return;
    current.value = (label, tone);
  }
}
