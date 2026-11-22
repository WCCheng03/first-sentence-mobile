import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/core/state/app_data_change.dart';

final DateTime _now = DateTime.utc(2026, 11, 5);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    AppDataChangeBus.instance.resetForTesting();
  });

  test(
    'providers watching the data revision rebuild after a bus change',
    () async {
      final bus = AppDataChangeBus();
      addTearDown(bus.dispose);
      final container = ProviderContainer(
        overrides: [appDataChangeBusProvider.overrideWithValue(bus)],
      );
      addTearDown(container.dispose);

      var builds = 0;
      final dependentProvider = Provider<int>((ref) {
        ref.watchAppDataRevision();
        return ++builds;
      });

      expect(container.read(dependentProvider), 1);
      bus.notify();
      await pumpEventQueue();

      expect(container.read(dependentProvider), 2);
    },
  );

  test('app resume bumps the data revision', () async {
    final bus = AppDataChangeBus();
    addTearDown(bus.dispose);
    final container = ProviderContainer(
      overrides: [appDataChangeBusProvider.overrideWithValue(bus)],
    );
    addTearDown(container.dispose);

    final initial = container.read(appDataRevisionProvider);
    container.read(appDataLifecycleRefreshProvider);
    WidgetsBinding.instance.handleAppLifecycleStateChanged(
      AppLifecycleState.resumed,
    );
    await pumpEventQueue();

    expect(container.read(appDataRevisionProvider), greaterThan(initial));
  });

  test('non-learning content-table writes notify the app-data bus', () async {
    final bus = AppDataChangeBus();
    addTearDown(bus.dispose);
    final db = AppDatabase.forTesting(NativeDatabase.memory(), bus: bus);
    addTearDown(db.close);
    final changed = Completer<void>();
    void onChanged() {
      if (!changed.isCompleted) changed.complete();
    }

    bus.addListener(onChanged);
    addTearDown(() => bus.removeListener(onChanged));

    await db
        .into(db.conversationRoles)
        .insert(
          ConversationRolesCompanion.insert(
            id: 'role.sync',
            spaceId: 'guest',
            name: 'Sync role',
            templateId: 'tutor',
            directorPrompt: 'Teach clearly.',
            sourceKind: 'preset',
            createdAt: _now,
            updatedAt: _now,
          ),
        );
    await changed.future.timeout(const Duration(seconds: 1));

    expect(bus.value, greaterThan(0));
  });

  test(
    'learning content-table writes do not notify the app-data bus',
    () async {
      final bus = AppDataChangeBus();
      addTearDown(bus.dispose);
      final db = AppDatabase.forTesting(NativeDatabase.memory(), bus: bus);
      addTearDown(db.close);

      await db
          .into(db.learningPacks)
          .insert(
            LearningPacksCompanion.insert(
              id: 'sync.pack',
              version: 1,
              title: 'Sync Pack',
              languageCode: 'en',
              languageName: 'English',
              contentHash: 'sync-hash',
              createdAt: _now,
              updatedAt: _now,
            ),
          );
      await pumpEventQueue();

      expect(bus.value, 0);
    },
  );
}
