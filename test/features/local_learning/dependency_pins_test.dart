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
}
