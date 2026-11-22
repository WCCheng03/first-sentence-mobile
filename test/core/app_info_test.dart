import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/app_info.dart';

void main() {
  test('app version stays in sync with pubspec.yaml', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    expect(pubspec, contains('version: $appVersion'));
    expect(
      File('lib/features/home/presentation/profile_screen.dart')
          .readAsStringSync(),
      isNot(contains('1.0.0-rc1+2003')),
    );
    expect(
      File('lib/features/local_learning/data/learning_backup_service.dart')
          .readAsStringSync(),
      isNot(contains('1.0.0-rc1+2003')),
    );
  });
}
