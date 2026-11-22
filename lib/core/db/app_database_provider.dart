import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../state/app_data_change.dart';
import 'app_database.dart';

/// App-wide database. Infrastructure provider: features watch it, core owns it.
final appDatabaseProvider = Provider<AppDatabase>((ref) {
  final database = AppDatabase(bus: ref.watch(appDataChangeBusProvider));
  ref.onDispose(database.close);
  return database;
});
