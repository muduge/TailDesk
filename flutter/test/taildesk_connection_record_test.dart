import 'package:flutter_test/flutter_test.dart';
import 'package:taildesk/common/taildesk_connection_record.dart';

import 'taildesk_pr2_support.dart';

void main() {
  late Map<String, dynamic> fixture;

  setUp(() => fixture = loadTailDeskPr2Fixture());

  test('shortens long tc addresses and classifies LAN separately from legacy', () {
    final tailcat = fixture['tailcat'] as String;
    expect(tailcat.length, greaterThan(40));
    expect(tailDeskClassifyAddress(tailcat), TailDeskRecordKind.tailcat);
    expect(tailDeskShortAddress(tailcat), fixture['tailcat_short']);
    expect(tailDeskDisplayAddress(tailcat), fixture['tailcat_short']);
    expect(tailDeskRecordBadge(tailcat), isNull);
    expect(tailDeskRecordId(tailcat), tailcat);
    expect(tailDeskShortAddress('tcshort'), 'tcshort');
    expect(tailDeskShortAddress('123456789012'), '123456789012');
    expect(tailDeskShortAddress('1234567890123'), '123456…123');

    expect(tailDeskClassifyAddress(fixture['lan_url'] as String),
        TailDeskRecordKind.lan);
    expect(tailDeskRecordId(fixture['lan_url'] as String), fixture['lan_id']);
    expect(tailDeskDisplayAddress(fixture['lan_url'] as String), fixture['lan_ip']);
    expect(tailDeskRecordBadge(fixture['lan_url'] as String), tailDeskLanBadge);
    expect(tailDeskRecordId(fixture['plain_ip'] as String),
        'lan:${fixture['plain_ip']}');

    expect(tailDeskClassifyAddress(fixture['legacy_port'] as String),
        TailDeskRecordKind.legacy);
    expect(tailDeskRecordId(fixture['legacy_port'] as String),
        fixture['legacy_port']);
    expect(tailDeskDisplayAddress(fixture['legacy_port'] as String),
        '192.168.31.20');
    expect(tailDeskClassifyAddress(fixture['legacy_user'] as String),
        TailDeskRecordKind.legacy);
    expect(tailDeskRecordId(fixture['legacy_user'] as String),
        fixture['legacy_user']);
    expect(tailDeskDisplayAddress(fixture['legacy_user'] as String),
        fixture['legacy_user_display']);
    expect(tailDeskRecordBadge(fixture['legacy_user'] as String), tailDeskLanBadge);

    expect(tailDeskClassifyAddress('TAILDESK:V:1;'), isNull);
    expect(tailDeskClassifyAddress('not an address'), isNull);
    expect(() => tailDeskRecordId('not an address'), throwsFormatException);
  });

  test('LAN and tc records stay distinct and legacy rows are not migrated', () {
    final store = TailDeskConnectionRecordStore();
    final tailcat = fixture['tailcat'] as String;
    store.upsert(tailDeskTestConnect(
      address: tailcat,
      hostname: 'mini',
      connectedAtMillis: 10,
    ));
    store.upsert(tailDeskTestConnect(
      address: fixture['lan_url'] as String,
      hostname: 'mini',
      connectedAtMillis: 20,
    ));
    store.upsert(tailDeskTestConnect(
      address: fixture['legacy_port'] as String,
      hostname: 'old-pc',
      connectedAtMillis: 5,
    ));
    store.upsert(tailDeskTestConnect(
      address: '  ${fixture['legacy_user']}  ',
      connectedAtMillis: 6,
    ));

    final recent = store.listRecent();
    expect(recent.map((record) => record.id), [
      fixture['lan_id'],
      tailcat,
      fixture['legacy_user'],
      fixture['legacy_port'],
    ]);
    expect(recent.first.displayAddress, fixture['lan_ip']);
    expect(recent.first.badge, 'LAN');
    expect(recent[1].displayAddress, fixture['tailcat_short']);
    expect(recent[1].alias, 'mini');
    expect(store.get(fixture['legacy_port'] as String)!.displayAddress,
        '192.168.31.20');
    expect(store.get('lan:192.168.31.20'), isNull);

    store.upsert(tailDeskTestConnect(
      address: fixture['lan_url_rotated_key'] as String,
      hostname: 'mini',
      connectedAtMillis: 30,
    ));
    expect(store.listRecent().where((record) => record.kind == TailDeskRecordKind.lan),
        hasLength(1));
    expect(store.get(fixture['lan_id'] as String)!.address,
        fixture['lan_url_rotated_key']);

    final rotated = fixture['lan_url_rotated_key'] as String;
    final original = fixture['lan_url'] as String;
    expect(
        tailDeskPreferredRecentIds(
          [original, rotated, fixture['tailcat'] as String],
          currentAddress: (id) => id == fixture['lan_id'] ? rotated : null,
        ),
        [rotated, fixture['tailcat']]);
    expect(
        tailDeskPreferredRecentIds([rotated, original]), [rotated]);
    expect(
        tailDeskPreferredRecentIds([
          fixture['legacy_port'] as String,
          fixture['plain_ip'] as String,
        ]),
        [fixture['legacy_port'], fixture['plain_ip']]);
  });

  test('sorts newest first with id as a stable tie break', () {
    final store = TailDeskConnectionRecordStore();
    store.upsert(tailDeskTestConnect(
      address: '10.0.0.2',
      connectedAtMillis: 10,
    ));
    store.upsert(tailDeskTestConnect(
      address: '10.0.0.1',
      connectedAtMillis: 10,
    ));
    store.upsert(tailDeskTestConnect(
      address: '10.1.0.1',
      connectedAtMillis: 11,
    ));
    expect(store.listRecent().map((record) => record.id), [
      'lan:10.1.0.1',
      'lan:10.0.0.1',
      'lan:10.0.0.2',
    ]);
  });

  test('stores a password only when remember is set', () {
    expect(
        tailDeskPasswordToStore(
          rememberPassword: false,
          password: 'secret',
        ),
        isEmpty);
    expect(
        tailDeskPasswordToStore(
          rememberPassword: true,
          password: 'secret',
        ),
        'secret');

    final store = TailDeskConnectionRecordStore();
    final id = fixture['lan_id'] as String;
    store.upsert(tailDeskTestConnect(
      address: fixture['lan_url'] as String,
      password: 'secret',
      rememberPassword: true,
      connectedAtMillis: 1,
    ));
    expect(store.get(id)!.password, 'secret');

    store.upsert(tailDeskTestConnect(
      address: fixture['lan_url'] as String,
      password: 'temp',
      rememberPassword: false,
      connectedAtMillis: 2,
    ));
    expect(store.get(id)!.password, isEmpty);
    expect(store.get(id)!.toJson().containsKey('password'), isFalse);

    store.upsert(tailDeskTestConnect(
      address: fixture['lan_url'] as String,
      password: 'secret',
      rememberPassword: true,
      connectedAtMillis: 3,
    ));
    store.upsert(tailDeskTestConnect(
      address: fixture['lan_url'] as String,
      password: 'secret',
      rememberPassword: false,
      connectedAtMillis: 4,
    ));
    expect(store.get(id)!.password, isEmpty);
  });

  test('keeps alias edits and defaults a new alias to the hostname', () {
    final store = TailDeskConnectionRecordStore();
    final tailcat = fixture['tailcat'] as String;
    store.upsert(tailDeskTestConnect(
      address: tailcat,
      hostname: 'mini',
      connectedAtMillis: 1,
    ));
    expect(store.get(tailcat)!.alias, 'mini');
    store.upsert(tailDeskTestConnect(
      address: tailcat,
      hostname: 'mini',
      alias: 'living-room',
      connectedAtMillis: 2,
    ));
    store.upsert(tailDeskTestConnect(
      address: tailcat,
      hostname: 'renamed',
      connectedAtMillis: 3,
    ));
    expect(store.get(tailcat)!.alias, 'living-room');
    expect(store.get(tailcat)!.hostname, 'renamed');
  });

  test('delete removes one row and clear history keeps favorites only', () {
    final store = TailDeskConnectionRecordStore();
    store.upsert(tailDeskTestConnect(
      address: fixture['plain_ip'] as String,
      connectedAtMillis: 1,
      favorite: true,
    ));
    store.upsert(tailDeskTestConnect(
      address: fixture['legacy_port'] as String,
      connectedAtMillis: 2,
    ));
    store.upsert(tailDeskTestConnect(
      address: fixture['legacy_user'] as String,
      connectedAtMillis: 3,
      favorite: true,
    ));
    store.upsert(tailDeskTestConnect(
      address: fixture['tailcat'] as String,
      connectedAtMillis: 4,
    ));

    expect(store.delete('missing'), isFalse);
    expect(store.delete(fixture['legacy_port'] as String), isTrue);
    expect(store.get(fixture['legacy_port'] as String), isNull);

    store.clearHistory();
    expect(store.listRecent(), isEmpty);
    expect(store.listFavorites().map((record) => record.id), [
      fixture['legacy_user'],
      'lan:${fixture['plain_ip']}',
    ]);

    store.upsert(tailDeskTestConnect(
      address: fixture['plain_ip'] as String,
      connectedAtMillis: 8,
    ));
    expect(store.listRecent().map((record) => record.id),
        ['lan:${fixture['plain_ip']}']);
    expect(store.listFavorites(), hasLength(2));
    expect(store.get('lan:${fixture['plain_ip']}')!.favorite, isTrue);
  });

  test('round-trips json without an empty password field', () {
    final store = TailDeskConnectionRecordStore();
    store.upsert(tailDeskTestConnect(
      address: fixture['tailcat'] as String,
      hostname: 'mini',
      password: 'temp',
      connectedAtMillis: 9,
    ));
    final restored =
        TailDeskConnectionRecordStore.fromJson(store.toJson());
    final record = restored.get(fixture['tailcat'] as String)!;
    expect(record.password, isEmpty);
    expect(record.toJson().containsKey('password'), isFalse);
    expect(record.alias, 'mini');
    expect(record.inHistory, isTrue);
    expect(restored.toJson(), store.toJson());
    expect(
        () => TailDeskConnectionRecordStore.fromJson({
              'records': [
                {...record.toJson(), 'id': 'other'},
              ],
            }),
        throwsFormatException);
  });
}
