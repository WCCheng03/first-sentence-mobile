import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('fsrs is pinned to the replay-compatible 2.0.1 release', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();

    expect(
      RegExp(r'^  fsrs: 2\.0\.1$', multiLine: true).hasMatch(pubspec),
      isTrue,
    );
  });

  test('Android bundles SQLite through sqlite3_flutter_libs', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();

    expect(
      RegExp(
        r'^  sqlite3_flutter_libs: 0\.5\.42$',
        multiLine: true,
      ).hasMatch(pubspec),
      isTrue,
      reason:
          'Android must package libsqlite3.so with the app instead of relying '
          'on a system-only SQLite library.',
    );
  });
}
