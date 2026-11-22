import 'dart:async';

/// Replays one query snapshot per change, coalescing changes that arrive while
/// a load is in flight into a single pending reload.
///
/// The loader is serialized: only one load runs at a time. A change observed
/// during an in-flight load marks a reload instead of starting a second one,
/// so the last observed change always wins and concurrent loads never race.
///
/// Load errors are forwarded to the stream without closing it, allowing the
/// next change to trigger a fresh reload.
Stream<T> watchLatestSnapshot<T>({
  required Stream<void> changes,
  required Future<T> Function() load,
}) {
  late final StreamController<T> controller;
  StreamSubscription<void>? changeSubscription;
  var loadInFlight = false;
  var reloadPending = false;
  var cancelled = false;
  var closed = false;

  void emitSnapshot(T snapshot) {
    if (cancelled || closed) {
      return;
    }
    controller.add(snapshot);
  }

  void emitError(Object error, StackTrace stackTrace) {
    if (cancelled || closed) {
      return;
    }
    controller.addError(error, stackTrace);
  }

  Future<void> runLoad() async {
    loadInFlight = true;
    try {
      final snapshot = await load();
      emitSnapshot(snapshot);
    } catch (error, stackTrace) {
      emitError(error, stackTrace);
    } finally {
      loadInFlight = false;
      if (!cancelled && !closed && reloadPending) {
        reloadPending = false;
        unawaited(runLoad());
      }
    }
  }

  controller = StreamController<T>(
    onListen: () {
      changeSubscription = changes.listen(
        (_) {
          if (loadInFlight) {
            reloadPending = true;
          } else {
            unawaited(runLoad());
          }
        },
        onError: emitError,
        onDone: () {
          closed = true;
          controller.close();
        },
        cancelOnError: false,
      );
      unawaited(runLoad());
    },
    onCancel: () async {
      cancelled = true;
      await changeSubscription?.cancel();
      changeSubscription = null;
    },
    onPause: () => changeSubscription?.pause(),
    onResume: () => changeSubscription?.resume(),
  );
  return controller.stream;
}
