import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Android backup excludes diagnostics and private local data', () {
    final manifest = File('android/app/src/main/AndroidManifest.xml')
        .readAsStringSync();
    expect(manifest, contains('android:fullBackupContent="@xml/backup_rules"'));
    expect(
      manifest,
      contains('android:dataExtractionRules="@xml/data_extraction_rules"'),
    );

    final legacyRules = File('android/app/src/main/res/xml/backup_rules.xml')
        .readAsStringSync();
    for (final excludedPath in [
      'diagnostics',
      'local_ai',
      'learning_generation',
      'learning_audio',
    ]) {
      expect(legacyRules, contains('domain="file" path="$excludedPath"'));
    }
    expect(legacyRules, contains('domain="database" path="."'));
    expect(legacyRules, contains('domain="sharedpref" path="."'));

    final extractionRules = File(
      'android/app/src/main/res/xml/data_extraction_rules.xml',
    ).readAsStringSync();
    expect(extractionRules, contains('<cloud-backup>'));
    expect(extractionRules, contains('<device-transfer>'));
    for (final excludedPath in [
      'diagnostics',
      'local_ai',
      'learning_generation',
      'learning_audio',
    ]) {
      expect(extractionRules, contains('domain="file" path="$excludedPath"'));
    }
    expect(extractionRules, contains('domain="database" path="."'));
    expect(extractionRules, contains('domain="sharedpref" path="."'));
  });
}
