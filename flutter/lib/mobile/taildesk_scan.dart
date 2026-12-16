import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../common.dart';
import '../common/taildesk_connect.dart';
import '../common/taildesk_qr_file.dart';
import 'pages/taildesk_scan_page.dart';

/// 打开相机扫码页，识别二维码文本后统一交给 [connectTailDeskInput]：
/// 支持 9 位数字短 ID、TAILDESK: 配对码、tc… 地址、lan: 与 IP。
Future<void> scanAndConnectTailDesk(BuildContext context) async {
  try {
    final text = await Navigator.of(context).push<String>(
      MaterialPageRoute(
          builder: (_) => TailDeskScanPage(
                acceptConnectInput: true,
                pickImage: () async {
                  final file = await ImagePicker()
                      .pickImage(source: ImageSource.gallery);
                  if (file == null) return null;
                  return loadTailDeskQrFile(file.path);
                },
              )),
    );
    if (!context.mounted || text == null) return;
    showToast('识别成功，正在连接…');
    await connectTailDeskInput(context, text);
  } on FormatException catch (error) {
    if (context.mounted) showToast(translate(error.message));
  } catch (_) {
    if (context.mounted) {
      showToast(
          translate('Unable to open the scanner or connect. Please try again'));
    }
  }
}
