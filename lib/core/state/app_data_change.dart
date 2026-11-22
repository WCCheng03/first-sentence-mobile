import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Broadcasts a monotonically increasing revision whenever persisted app data
/// changes and cached Riverpod providers need to be recomputed.
///
/// The bus uses a [ValueNotifier] instead of a broadcast stream so a provider
/// created after an early write still observes the latest revision. Updates are
/// synchronous: cached providers are invalidated before the write completes,
/// which keeps a late provider refresh from racing a following read or a
/// container teardown.
class AppDataChangeBus extends ValueNotifier<int> {
  AppDataChangeBus() : super(0);

  /// Default process-wide bus used by production databases and tests that do
  /// not override [appDataChangeBusProvider].
  static final AppDataChangeBus instance = AppDataChangeBus();

  bool _disposed = false;

  /// Publishes one revision bump.
  void notify() {
    if (_disposed) {
      return;
    }
    value = value + 1;
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  /// Resets the shared bus between tests.
  void resetForTesting() {
    if (_disposed) {
      return;
    }
    value = 0;
  }
}

/// Scoped bus override point. The default is the shared [AppDataChangeBus.instance].
final appDataChangeBusProvider = Provider<AppDataChangeBus>(
  (ref) => AppDataChangeBus.instance,
);

/// Latest observed app-data revision.
///
/// It listens to both the scoped bus and the default process-wide bus so a
/// database created without an explicit override still refreshes the container.
final appDataRevisionProvider = NotifierProvider<AppDataRevision, int>(
  AppDataRevision.new,
);

class AppDataRevision extends Notifier<int> {
  @override
  int build() {
    final scopedBus = ref.watch(appDataChangeBusProvider);
    final buses = <AppDataChangeBus>{scopedBus, AppDataChangeBus.instance};

    var revision = 0;
    for (final bus in buses) {
      if (bus.value > revision) {
        revision = bus.value;
      }
    }

    var disposed = false;
    void onChanged() {
      if (disposed) {
        return;
      }
      revision++;
      state = revision;
    }

    for (final bus in buses) {
      bus.addListener(onChanged);
    }
    ref.onDispose(() {
      disposed = true;
      for (final bus in buses) {
        bus.removeListener(onChanged);
      }
    });

    return revision;
  }
}

/// Resume-only revision for reads whose key depends on the local calendar day.
///
/// Background/foreground transitions are the command boundary that
/// re-evaluates the local date. Other app-data writes must not force those keys
/// to rebuild.
final appResumeRevisionProvider = NotifierProvider<AppResumeRevision, int>(
  AppResumeRevision.new,
);

class AppResumeRevision extends Notifier<int> {
  @override
  int build() => 0;

  void resume() {
    state = state + 1;
  }
}

/// Refreshes cached data when the app returns to the foreground.
///
/// Background/foreground transitions can complete work outside the widget tree;
/// a resume is the safest point to re-read persisted state without manual pulls.
final appDataLifecycleRefreshProvider = Provider<Object?>((ref) {
  WidgetsFlutterBinding.ensureInitialized();
  final bus = ref.watch(appDataChangeBusProvider);
  final observer = _AppDataLifecycleObserver(
    bus,
    () => ref.read(appResumeRevisionProvider.notifier).resume(),
  );
  WidgetsBinding.instance.addObserver(observer);
  ref.onDispose(() => WidgetsBinding.instance.removeObserver(observer));
  return null;
});

class _AppDataLifecycleObserver with WidgetsBindingObserver {
  const _AppDataLifecycleObserver(this._bus, this._onResume);

  final AppDataChangeBus _bus;
  final void Function() _onResume;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _onResume();
      _bus.notify();
    }
  }
}

extension AppDataRevisionRefX<StateT extends Object?> on Ref<StateT> {
  /// Makes a provider re-run whenever persisted app data changes.
  void watchAppDataRevision() => watch(appDataRevisionProvider);

  /// Signals that a non-database write (secure storage, file config, etc.)
  /// should refresh cached providers.
  void notifyAppDataChanged() => read(appDataChangeBusProvider).notify();
}

extension AppDataRevisionWidgetRefX on WidgetRef {
  /// Makes a widget rebuild whenever persisted app data changes.
  void watchAppDataRevision() => watch(appDataRevisionProvider);

  /// Signals that a non-database write should refresh cached providers.
  void notifyAppDataChanged() => read(appDataChangeBusProvider).notify();
}
