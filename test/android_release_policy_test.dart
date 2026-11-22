import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('release builds require a private upload keystore', () {
    final gradle = File('android/app/build.gradle.kts').readAsStringSync();

    expect(gradle, contains('Release builds require android/key.properties'));
    expect(gradle, contains('Release keystore file was not found'));
    expect(gradle, isNot(contains('signingConfigs.getByName("debug")')));
    expect(gradle, contains('isMinifyEnabled = true'));
    expect(gradle, contains('isShrinkResources = true'));
    expect(gradle, contains('org/bouncycastle/pqc/**'));
    expect(File('android/key.properties.example').existsSync(), isTrue);

    final gitignore = File('.gitignore').readAsStringSync();
    expect(gitignore, contains('android/key.properties'));
    expect(gitignore, contains('*.jks'));
    expect(gitignore, contains('*.keystore'));
  });

  test('recommended release APKs are split by ABI', () {
    final readme = File('README.md').readAsStringSync();
    final development = File('docs/DEVELOPMENT.md').readAsStringSync();
    final ci = File('.github/workflows/ci.yml').readAsStringSync();

    expect(readme, contains('flutter build apk --release --split-per-abi'));
    expect(readme, contains('app-arm64-v8a-release.apk'));
    expect(
      development,
      contains('flutter build apk --release --split-per-abi'),
    );
    expect(ci, contains('flutter build apk --release --split-per-abi'));
    expect(ci, contains('app-arm64-v8a-release.apk'));
  });

  test('release and debug allow local model gateways', () {
    final releaseConfig = File(
      'android/app/src/main/res/xml/network_security_config.xml',
    ).readAsStringSync();
    expect(releaseConfig, contains('cleartextTrafficPermitted="true"'));
    expect(releaseConfig, isNot(contains('120.24.255.166')));
    expect(releaseConfig, isNot(contains('192.168.1.3')));
    expect(releaseConfig, isNot(contains('10.0.2.2')));

    // Debug builds reuse this main config; there is no debug-only override.
  });

  test('Android no longer exposes or bridges the system TTS engine', () {
    final manifest = File('android/app/src/main/AndroidManifest.xml')
        .readAsStringSync();
    final mainActivity = File(
      'android/app/src/main/kotlin/com/langrage/langrage_mobile/MainActivity.kt',
    ).readAsStringSync();

    expect(manifest, isNot(contains('android.intent.action.TTS_SERVICE')));
    expect(mainActivity, isNot(contains('TextToSpeech')));
    expect(mainActivity, isNot(contains('langrage/tts')));
  });

  test('night launch theme uses the dark canvas instead of a light flash', () {
    final styles = File('android/app/src/main/res/values-night/styles.xml')
        .readAsStringSync();

    expect(styles, contains('Theme.Black.NoTitleBar'));
    expect(styles, contains('#0E141B'));
  });
}
