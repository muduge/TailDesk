import 'package:taildesk/common/taildesk_connect.dart' show TailDeskLanDirectory;
import 'package:taildesk/desktop/cloud/taildesk_cloud_api.dart';
import 'package:taildesk/models/peer_model.dart';

/// 设备「在线」的统一判定口径（Windows / Linux / macOS 桌面与 Android 移动端共用）。
///
/// TailDesk 没有中心 rendezvous 服务器，`Peer.online`（RustDesk 的在线推送）
/// 基本拿不到，所以在线状态按三个可信来源合并判断：
/// 1. 对端自己报了在线；
/// 2. 局域网发现到了这台设备；
/// 3. 云端 `/api/devices` 里它的心跳还在 [kDeviceOnlineWindowMs] 内。
///
/// 之前侧栏「我的设备」只看 `peer.online`，而「全部设备」还叠加了云端心跳，
/// 于是同一台设备会一处显示在线、一处显示离线。所有页面都改用这里。
const int kDeviceOnlineWindowMs = 180000;

/// 按 [id] 判断是否在线。
bool isDeviceOnlineAnywhere(
  String id, {
  bool peerReportedOnline = false,
  int windowMs = kDeviceOnlineWindowMs,
}) {
  if (id.isEmpty) return false;
  if (peerReportedOnline) return true;
  if (TailDeskLanDirectory.instance.match(id) != null) return true;
  return TailDeskCloudApi.instance.isDeviceOnline(id, windowMs: windowMs);
}

/// [Peer] 版本：内部带上 `peer.online` 这个来源。
bool isPeerOnlineAnywhere(Peer peer,
        {int windowMs = kDeviceOnlineWindowMs}) =>
    isDeviceOnlineAnywhere(
      peer.id,
      peerReportedOnline: peer.online,
      windowMs: windowMs,
    );
