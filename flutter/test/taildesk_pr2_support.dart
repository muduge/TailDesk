import 'dart:convert';
import 'dart:io';

import 'package:taildesk/common/taildesk_connection_record.dart';

Map<String, dynamic> loadTailDeskPr2Fixture() => jsonDecode(
      File('test/fixtures/taildesk_pr2_records.json').readAsStringSync(),
    ) as Map<String, dynamic>;

TailDeskConnectEvent tailDeskTestConnect({
  required String address,
  required int connectedAtMillis,
  String hostname = '',
  String alias = '',
  String password = '',
  bool rememberPassword = false,
  bool? favorite,
}) {
  return TailDeskConnectEvent(
    address: address,
    hostname: hostname,
    alias: alias,
    password: password,
    rememberPassword: rememberPassword,
    connectedAtMillis: connectedAtMillis,
    favorite: favorite,
  );
}
