import 'package:taildesk/common/taildesk_connection.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('connection label waits for a probe before naming the path', () {
    expect(tailDeskConnectionLabel('Tailcat'), 'Checking the link');
    expect(tailDeskConnectionDescription('Tailcat'),
        'Checking the link · WireGuard encrypted connection');
    expect(tailDeskConnectionLabel('TCP'), isNull);
    expect(tailDeskConnectionDescription('WebRTC'), isNull);
  });

  test('direct and relay status include encryption and relay guidance', () {
    expect(tailDeskConnectionLabel('Tailcat/P2P'), 'P2P direct');
    expect(tailDeskConnectionDescription('Tailcat/P2P'),
        'P2P direct · WireGuard encrypted connection');
    expect(tailDeskConnectionLabel('Tailcat/DERP'), 'DERP relay');
    expect(tailDeskConnectionDescription('Tailcat/DERP'),
        'DERP relay · WireGuard encrypted connection; hole punching failed, speed may be limited');
    expect(tailDeskConnectionLabel('LAN'), 'LAN direct');
    expect(tailDeskConnectionDescription('LAN'),
        'LAN direct · encrypted connection');
    expect(tailDeskRelaySuffix('LAN', ''), '');
    expect(tailDeskConnectionAsset('secure', 'LAN', ''), 'assets/secure.svg');
    expect(tailDeskConnectionShowsSecureGlyph('LAN'), isTrue);
    expect(tailDeskConnectionLabel('Direct'), 'Unverified identity');
    expect(tailDeskConnectionDescription('Direct'), 'Unverified identity');
    expect(tailDeskConnectionDescription('Direct'), isNot(contains('encrypted')));
    expect(tailDeskConnectionShowsSecureGlyph('Direct'), isFalse);
    expect(tailDeskRelaySuffix('Direct', ''), '');
    expect(tailDeskInsecureDismissLabel('insecure-connection-nocancel-hasclose'),
        'Disconnect');
    expect(
        tailDeskInsecureDismissLabel('insecure-connection-changed-error'),
        'Cancel');
  });

  test('path label and glyph follow unknown, DERP, P2P, then DERP again', () {
    PublishedConnection step(String name, Map<String, dynamic> evt) {
      final published = publishedConnectionFromEvent(name, evt);
      expect(published, isNotNull);
      return published!;
    }

    final unknown = step('connection_ready', {
      'secure': 'true',
      'direct': 'unknown',
      'stream_type': 'Tailcat',
    });
    expect(unknown.direct, isNull);
    expect(connectionDirectFromCache(null), unknown.direct);
    expect(tailDeskConnectionLabel(unknown.streamType), 'Checking the link');
    expect(
      tailDeskRelaySuffix(unknown.streamType, 'unknown'),
      '',
    );
    expect(
      tailDeskConnectionAsset('secure', unknown.streamType, 'unknown'),
      'assets/secure.svg',
    );

    final derp = step('tailcat_path', {
      'direct': 'false',
      'stream_type': 'Tailcat/DERP',
    });
    expect(derp.direct, isFalse);
    expect(derp.secure, isTrue);
    expect(tailDeskConnectionLabel(derp.streamType), 'DERP relay');
    expect(tailDeskRelaySuffix(derp.streamType, '_relay'), '_relay');
    expect(
      tailDeskConnectionAsset('secure', derp.streamType, '_relay'),
      'assets/secure_relay.svg',
    );

    final p2p = step('tailcat_path', {
      'direct': 'true',
      'stream_type': 'Tailcat/P2P',
    });
    expect(p2p.direct, isTrue);
    expect(tailDeskConnectionLabel(p2p.streamType), 'P2P direct');
    expect(tailDeskRelaySuffix(p2p.streamType, ''), '');
    expect(
      tailDeskConnectionAsset('secure', p2p.streamType, ''),
      'assets/secure.svg',
    );

    final fallback = step('tailcat_path', {
      'direct': 'false',
      'stream_type': 'Tailcat/DERP',
    });
    expect(fallback.direct, isFalse);
    expect(tailDeskConnectionLabel(fallback.streamType), 'DERP relay');
    expect(
      tailDeskConnectionAsset('secure', fallback.streamType, '_relay'),
      'assets/secure_relay.svg',
    );
    expect(
      connectionDirectFromCache(fallback.direct),
      isFalse,
    );
  });

  test('a path event without stream_type still names DERP or P2P', () {
    final derp = publishedConnectionFromEvent('tailcat_path', {
      'direct': 'false',
    });
    expect(derp?.streamType, 'Tailcat/DERP');
    expect(tailDeskConnectionLabel(derp!.streamType), 'DERP relay');

    final p2p = publishedConnectionFromEvent('tailcat_path', {
      'direct': 'true',
    });
    expect(p2p?.streamType, 'Tailcat/P2P');
    expect(tailDeskConnectionLabel(p2p!.streamType), 'P2P direct');
  });
}
