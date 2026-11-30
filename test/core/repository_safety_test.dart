import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../scripts/check_repository_safety.dart';

void main() {
  late Directory repository;

  setUp(() async {
    repository = await Directory.systemTemp.createTemp('repo-safety-');
    await _git(repository, ['init', '-b', 'main']);
    await _git(repository, ['config', 'user.name', 'Safety Test']);
    await _git(repository, ['config', 'user.email', 'safety@example.test']);
  });

  tearDown(() async {
    if (await repository.exists()) {
      await repository.delete(recursive: true);
    }
  });

  test('repository safety check accepts a clean tracked tree', () async {
    await File('${repository.path}/README.md').writeAsString('clean\n');
    await _git(repository, ['add', '.']);
    await _git(repository, ['commit', '-m', 'clean']);

    final violations = await checkRepositorySafety(repository);

    expect(violations, isEmpty, reason: violations.join('\n'));
  });

  test('repository safety check rejects a tracked signing file', () async {
    final sensitive = File('${repository.path}/android/key.properties');
    await sensitive.parent.create(recursive: true);
    await sensitive.writeAsString('storePassword=not-for-source-control\n');
    await _git(repository, ['add', '-f', 'android/key.properties']);
    await _git(repository, ['commit', '-m', 'unsafe']);

    final violations = await checkRepositorySafety(repository);

    expect(violations, isNotEmpty);
    expect(violations.join('\n'), contains('android/key.properties'));
  });
}

Future<void> _git(Directory repository, List<String> arguments) async {
  final result = await Process.run(
    'git',
    arguments,
    workingDirectory: repository.path,
  );
  if (result.exitCode != 0) {
    throw StateError('git ${arguments.join(' ')} failed: ${result.stderr}');
  }
}
