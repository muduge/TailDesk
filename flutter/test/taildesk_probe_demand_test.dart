import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:taildesk/common/taildesk_probe_demand.dart';

void main() {
  test('demand string carries share, background, and screen', () {
    expect(
      tailDeskProbeDemandValue(
        shareVisible: true,
        background: false,
        screenOff: false,
      ),
      'share=1,background=0,screen=0',
    );
    expect(
      tailDeskProbeDemandValue(
        shareVisible: false,
        background: true,
        screenOff: true,
      ),
      'share=0,background=1,screen=1',
    );
  });

  test('paused hidden and detached stop probes, inactive does not', () {
    expect(tailDeskLifecycleAsleep(AppLifecycleState.paused), isTrue);
    expect(tailDeskLifecycleAsleep(AppLifecycleState.hidden), isTrue);
    expect(tailDeskLifecycleAsleep(AppLifecycleState.detached), isTrue);
    expect(tailDeskLifecycleAsleep(AppLifecycleState.inactive), isFalse);
    expect(tailDeskLifecycleAsleep(AppLifecycleState.resumed), isFalse);
  });

  test('a slower demand write cannot finish as the applied value', () async {
    final values = <String>[];
    var inFlight = 0;
    var maxInFlight = 0;
    final release = Completer<void>();
    final started = Completer<void>();
    TailDeskProbeDemand.debugResetForTesting();
    TailDeskProbeDemand.debugWriteForTesting = (value) async {
      inFlight++;
      if (inFlight > maxInFlight) maxInFlight = inFlight;
      values.add(value);
      if (!started.isCompleted) started.complete();
      try {
        if (values.length == 1) await release.future;
      } finally {
        inFlight--;
      }
    };

    TailDeskProbeDemand.setShareVisible(true);
    await started.future;
    expect(values, ['share=1,background=0,screen=0']);
    expect(inFlight, 1);

    TailDeskProbeDemand.setLifecycle(AppLifecycleState.paused);
    TailDeskProbeDemand.setShareVisible(false);
    expect(values, hasLength(1));

    release.complete();
    await TailDeskProbeDemand.debugDrainForTesting();
    expect(maxInFlight, 1);
    expect(values, [
      'share=1,background=0,screen=0',
      'share=0,background=1,screen=1',
    ]);
    TailDeskProbeDemand.debugResetForTesting();
  });

  test('a burst keeps only the newest demand that has not started', () async {
    final values = <String>[];
    var inFlight = 0;
    var maxInFlight = 0;
    TailDeskProbeDemand.debugResetForTesting();
    TailDeskProbeDemand.debugWriteForTesting = (value) async {
      inFlight++;
      if (inFlight > maxInFlight) maxInFlight = inFlight;
      values.add(value);
      inFlight--;
    };

    TailDeskProbeDemand.setShareVisible(true);
    TailDeskProbeDemand.setLifecycle(AppLifecycleState.paused);
    TailDeskProbeDemand.setLifecycle(AppLifecycleState.resumed);
    await TailDeskProbeDemand.debugDrainForTesting();

    expect(maxInFlight, 1);
    expect(values, ['share=1,background=0,screen=0']);
    TailDeskProbeDemand.debugResetForTesting();
  });
}
