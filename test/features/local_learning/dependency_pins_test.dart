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

  test('Android bundles SQLite instead of loading a system-only library', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();

    expect(
      RegExp(r'^\s+android:\s+system\s*$', multiLine: true).hasMatch(pubspec),
      isFalse,
      reason:
          'Android does not expose libsqlite3.so through the app linker '
          'namespace, so the sqlite3 hook must bundle its own binary.',
    );
  });
}
