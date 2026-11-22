import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/async/watch_latest_snapshot.dart';

void main() {
  group('watchLatestSnapshot', () {
    test('emits the initial load', () async {
      final changes = StreamController<void>();
      var loads = 0;
      final firstSnapshot = Completer<int>();
      final sub = watchLatestSnapshot<int>(
        changes: changes.stream,
        load: () async => loads++,
      ).listen(firstSnapshot.complete);

      expect(await firstSnapshot.future, 0);

      await sub.cancel();
      await changes.close();
    });

    test(
      'coalesces three changes during an in-flight load into one reload',
      () async {
        final changes = StreamController<void>();
        final firstLoad = Completer<int>();
        final loaderCalls = <int>[];
        final snapshots = <int>[];
        var call = 0;
        Completer<int>? held;

        final sub = watchLatestSnapshot<int>(
          changes: changes.stream,
          load: () {
            final index = call++;
            loaderCalls.add(index);
            if (index == 0) {
              held = firstLoad;
              return firstLoad.future;
            }
            // The reload returns the latest observed state: the three changes
            // collapsed into value 3.
            return Future<int>.value(3);
          },
        ).listen(snapshots.add);

        await Future<void>.delayed(Duration.zero);
        expect(loaderCalls, [0]);

        changes.add(null);
        changes.add(null);
        changes.add(null);
        await Future<void>.delayed(Duration.zero);
        expect(loaderCalls, [
          0,
        ], reason: 'loads are serialized while in flight');

        held!.complete(0);
        await Future<void>.delayed(Duration.zero);
        await Future<void>.delayed(Duration.zero);
        expect(loaderCalls, [
          0,
          1,
        ], reason: 'three changes merge into one reload');
        expect(snapshots, [0, 3]);

        await sub.cancel();
        await changes.close();
      },
    );

    test('forwards load errors and reloads after the next change', () async {
      final changes = StreamController<void>();
      final errors = <Object>[];
      final loads = <int>[];
      var call = 0;

      final sub = watchLatestSnapshot<int>(
        changes: changes.stream,
        load: () {
          final index = call++;
          loads.add(index);
          if (index == 0) {
            return Future<int>.error(StateError('boom'));
          }
          // The reload returns the latest observed state: the three changes
          // collapsed into value 3.
          return Future<int>.value(3);
        },
      ).listen((_) {}, onError: errors.add);

      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(errors.single, isA<StateError>());
      expect(loads, [0]);

      changes.add(null);
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(loads, [0, 1], reason: 'the stream stays open after a load error');
      expect(errors.length, 1, reason: 'the reload succeeds without an error');

      await sub.cancel();
      await changes.close();
    });

    test(
      'cancellation prevents a late load result from being emitted',
      () async {
        final changes = StreamController<void>();
        final held = Completer<int>();
        final snapshots = <int>[];

        final sub = watchLatestSnapshot<int>(
          changes: changes.stream,
          load: () => held.future,
        ).listen(snapshots.add);

        await Future<void>.delayed(Duration.zero);
        await sub.cancel();
        held.complete(42);
        await Future<void>.delayed(Duration.zero);

        expect(snapshots, isEmpty, reason: 'late results are discarded');
        expect(
          changes.hasListener,
          isFalse,
          reason: 'change source is released',
        );
        await changes.close();
      },
    );
    test(
      'closing the change source during an in-flight load emits nothing',
      () async {
        final changes = StreamController<void>();
        final held = Completer<int>();
        final snapshots = <int>[];

        final sub = watchLatestSnapshot<int>(
          changes: changes.stream,
          load: () => held.future,
        ).listen(snapshots.add);

        await Future<void>.delayed(Duration.zero);

        // Close without awaiting so the load can settle while the controller
        // close is still pending; the loader must tolerate that window.
        unawaited(changes.close());
        held.complete(42);

        await Future<void>.delayed(Duration.zero);
        await Future<void>.delayed(Duration.zero);

        expect(
          snapshots,
          isEmpty,
          reason: 'a closed controller must not receive late load results',
        );

        await sub.cancel();
        await changes.close();
      },
    );
  });
}
