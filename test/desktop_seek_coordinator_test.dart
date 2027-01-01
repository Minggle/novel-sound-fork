import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/desktop_platform.dart';

void main() {
  test(
    'replays seek issued before media loads when duration arrives and suppresses pre-seek ticks',
    () async {
      final seeks = <Duration>[];
      Completer<void>? secondSeekGate;
      final coordinator = DesktopSeekCoordinator((target) async {
        seeks.add(target);
        if (seeks.length == 2) {
          await secondSeekGate?.future;
        }
      });

      // First seek arrives while libmpv is still opening the stream (duration=0).
      await coordinator.seek(
        const Duration(seconds: 125),
        currentDuration: Duration.zero,
      );
      expect(seeks, [const Duration(seconds: 125)]);
      expect(coordinator.pendingSeek, const Duration(seconds: 125));

      // Transient zero position before load completes must not be forwarded.
      expect(coordinator.onPosition(Duration.zero), isFalse);

      // Stream finishes loading and reports duration -> replays pending seek.
      secondSeekGate = Completer<void>();
      coordinator.onDuration(const Duration(seconds: 300));
      expect(seeks, [
        const Duration(seconds: 125),
        const Duration(seconds: 125),
      ]);
      expect(coordinator.pendingSeek, isNull);

      // While the replayed seek is still settling, a 0.15s tick from chapter
      // start must be suppressed so it cannot overwrite the saved checkpoint.
      expect(
        coordinator.onPosition(const Duration(milliseconds: 150)),
        isFalse,
      );

      secondSeekGate.complete();
      await Future<void>.delayed(Duration.zero);

      expect(
        coordinator.onPosition(const Duration(seconds: 125, milliseconds: 200)),
        isTrue,
      );
    },
  );

  test(
    'replays pending seek when an unrelated early position arrives before duration',
    () async {
      final seeks = <Duration>[];
      final coordinator = DesktopSeekCoordinator((target) async {
        seeks.add(target);
      });

      await coordinator.seek(
        const Duration(seconds: 90),
        currentDuration: Duration.zero,
      );
      expect(seeks, [const Duration(seconds: 90)]);

      // mpv starts playing at 0.2s because the early seek was dropped.
      expect(
        coordinator.onPosition(const Duration(milliseconds: 200)),
        isFalse,
      );
      await Future<void>.delayed(Duration.zero);
      expect(seeks, [const Duration(seconds: 90), const Duration(seconds: 90)]);
      expect(coordinator.onPosition(const Duration(seconds: 90)), isTrue);
    },
  );

  test(
    'does not replay when mpv already landed near the seek target',
    () async {
      final seeks = <Duration>[];
      final coordinator = DesktopSeekCoordinator((target) async {
        seeks.add(target);
      });

      await coordinator.seek(
        const Duration(seconds: 60),
        currentDuration: Duration.zero,
      );
      expect(
        coordinator.onPosition(const Duration(seconds: 60, milliseconds: 400)),
        isTrue,
      );
      coordinator.onDuration(const Duration(seconds: 300));
      await Future<void>.delayed(Duration.zero);

      expect(seeks, [const Duration(seconds: 60)]);
    },
  );

  test('reset drops stale pending seeks across open/reopen', () async {
    final seeks = <Duration>[];
    final coordinator = DesktopSeekCoordinator((target) async {
      seeks.add(target);
    });

    await coordinator.seek(
      const Duration(seconds: 75),
      currentDuration: Duration.zero,
    );
    coordinator.reset();
    coordinator.onDuration(const Duration(seconds: 300));
    await Future<void>.delayed(Duration.zero);

    expect(seeks, [const Duration(seconds: 75)]);
    expect(coordinator.onPosition(const Duration(milliseconds: 200)), isTrue);
  });
}
