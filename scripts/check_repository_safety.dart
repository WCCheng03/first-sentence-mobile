import 'dart:convert';
import 'dart:io';

const Set<String> _binaryExtensions = {
  '.apk',
  '.aab',
  '.db',
  '.dex',
  '.gif',
  '.ico',
  '.jar',
  '.jpeg',
  '.jpg',
  '.jks',
  '.keystore',
  '.otf',
  '.pdf',
  '.png',
  '.so',
  '.sqlite',
  '.sqlite3',
  '.ttf',
  '.webp',
  '.woff',
  '.woff2',
  '.zip',
};

final RegExp _sensitivePathPattern = RegExp(
  r'(^|/)(?:\.env(?:\.[^/]+)?|key\.properties|local\.properties)$|'
  r'\.(?:jks|keystore|pem|key|p12|pfx)$',
  caseSensitive: false,
);

final RegExp _secretPattern = RegExp(
  r'sk-[A-Za-z0-9_-]{20,}|'
  r'AIza[0-9A-Za-z_-]{20,}|'
  r'gh[pousr]_[A-Za-z0-9]{20,}|'
  r'AKIA[0-9A-Z]{16}|'
  r'xox[baprs]-[A-Za-z0-9-]{10,}|'
  r'-----BEGIN (?:RSA |EC |OPENSSH )?PRIVATE KEY-----',
);

Future<void> main(List<String> arguments) async {
  final repository = Directory(
    _argumentValue(arguments, '--repo') ?? Directory.current.path,
  );
  final violations = await checkRepositorySafety(repository);
  if (violations.isEmpty) {
    stdout.writeln('Repository safety check passed.');
    return;
  }
  stderr.writeln('Repository safety check failed:');
  for (final violation in violations) {
    stderr.writeln('- $violation');
  }
  exitCode = 1;
}

Future<List<String>> checkRepositorySafety(Directory repository) async {
  final root = repository.absolute.path;
  final violations = <String>{};
  final trackedResult = await Process.run('git', [
    'ls-files',
    '-z',
  ], workingDirectory: root);
  if (trackedResult.exitCode != 0) {
    return ['not a Git repository: $root'];
  }

  final trackedPaths = (trackedResult.stdout as String)
      .split('\u0000')
      .where((path) => path.isNotEmpty);
  for (final path in trackedPaths) {
    if (_isSensitivePath(path)) {
      violations.add('tracked sensitive file: $path');
      continue;
    }
    if (!_isTextCandidate(path)) {
      continue;
    }
    final file = File('$root${Platform.pathSeparator}$path');
    if (!await file.exists()) {
      continue;
    }
    final bytes = await file.readAsBytes();
    if (bytes.length > 2 * 1024 * 1024 || bytes.contains(0)) {
      continue;
    }
    final text = utf8.decode(bytes, allowMalformed: true);
    if (_secretPattern.hasMatch(text)) {
      violations.add('possible secret in tracked file: $path');
    }
  }

  final historyPaths = await Process.run('git', [
    'log',
    '--all',
    '--name-only',
    '--pretty=format:',
  ], workingDirectory: root);
  if (historyPaths.exitCode == 0) {
    for (final path in (historyPaths.stdout as String).split(
      RegExp(r'\r?\n'),
    )) {
      if (path.isNotEmpty && _isSensitivePath(path)) {
        violations.add('sensitive file in Git history: $path');
      }
    }
  }

  final historyPatch = await Process.run('git', [
    'log',
    '-p',
    '--all',
    '--no-ext-diff',
    '--unified=0',
    '--',
    '.',
  ], workingDirectory: root);
  if (historyPatch.exitCode == 0 &&
      _secretPattern.hasMatch(historyPatch.stdout as String)) {
    violations.add('possible secret in Git history');
  }

  return violations.toList()..sort();
}

String? _argumentValue(List<String> arguments, String name) {
  final index = arguments.indexOf(name);
  if (index < 0 || index + 1 >= arguments.length) {
    return null;
  }
  return arguments[index + 1];
}

bool _isSensitivePath(String path) {
  final normalized = path.replaceAll('\\', '/');
  if (normalized.endsWith('.example') || normalized.endsWith('.sample')) {
    return false;
  }
  return _sensitivePathPattern.hasMatch(normalized);
}

bool _isTextCandidate(String path) {
  final lower = path.toLowerCase();
  return !_binaryExtensions.any(lower.endsWith);
}
