import 'package:drift/drift.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../db/app_database.dart';
import '../db/app_database_provider.dart';
import '../diagnostics/diagnostics_providers.dart';

final appThemeModeProvider =
    AsyncNotifierProvider<AppThemeModeController, ThemeMode>(
      AppThemeModeController.new,
    );

class AppThemeModeController extends AsyncNotifier<ThemeMode> {
  static const _storageKey = 'app.theme_mode';

  @override
  Future<ThemeMode> build() async {
    final database = ref.watch(appDatabaseProvider);
    final diagnostics = ref.read(appDiagnosticsProvider);
    try {
      final saved = await (database.select(
        database.syncState,
      )..where((table) => table.key.equals(_storageKey))).getSingleOrNull();
      return switch (saved?.value) {
        'light' => ThemeMode.light,
        'dark' => ThemeMode.dark,
        _ => ThemeMode.system,
      };
    } catch (error, stackTrace) {
      diagnostics.record(error, stackTrace, source: 'app-theme-mode-read');
      return ThemeMode.system;
    }
  }

  Future<void> select(ThemeMode mode) async {
    final previous = state.valueOrNull ?? ThemeMode.system;
    if (state.isLoading || mode == previous) return;

    final database = ref.read(appDatabaseProvider);
    state = const AsyncLoading<ThemeMode>().copyWithPrevious(
      AsyncData(previous),
    );
    try {
      await database
          .into(database.syncState)
          .insertOnConflictUpdate(
            SyncStateCompanion.insert(
              key: _storageKey,
              value: Value(mode.name),
              updatedAt: Value(DateTime.now().toUtc()),
            ),
          );
      state = AsyncData(mode);
    } catch (_) {
      state = AsyncData(previous);
      rethrow;
    }
  }
}
