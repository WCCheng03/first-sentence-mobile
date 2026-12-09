import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('cards never use section header title rows', () {
    final offenders = <String>[];

    for (final entity in Directory('lib').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) {
        continue;
      }
      if (entity.readAsStringSync().contains('SectionHeader')) {
        offenders.add(entity.path);
      }
    }

    expect(
      offenders,
      isEmpty,
      reason: 'Card title rows remain in:\n${offenders.join('\n')}',
    );
  });
}
