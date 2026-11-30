import 'dart:convert';
import 'dart:io';

const String _defaultGradleReport =
    'build/app/reports/resolved-release-runtime-dependencies.txt';

Future<void> main(List<String> arguments) async {
  final root = Directory.current;
  final queries = <_OsvQuery>[
    ...await _pubQueries(File('${root.path}/pubspec.lock')),
    ...await _mavenQueries(
      File(
        '${root.path}/${_argumentValue(arguments, '--gradle-report') ?? _defaultGradleReport}',
      ),
    ),
  ];
  if (queries.isEmpty) {
    stderr.writeln('No dependencies found for OSV scan.');
    exitCode = 1;
    return;
  }

  final findings = await _queryOsv(queries);
  if (findings.isEmpty) {
    stdout.writeln('OSV scan passed for ${queries.length} dependencies.');
    return;
  }
  stderr.writeln('OSV scan found ${findings.length} advisory record(s):');
  for (final finding in findings) {
    stderr.writeln(
      '- ${finding.query.ecosystem} ${finding.query.name} '
      '${finding.query.version}: ${finding.advisoryId}',
    );
  }
  exitCode = 1;
}

Future<List<_OsvQuery>> _pubQueries(File lockFile) async {
  if (!await lockFile.exists()) {
    throw FileSystemException('pubspec.lock is missing', lockFile.path);
  }
  final queries = <_OsvQuery>[];
  String? current;
  for (final line in await lockFile.readAsLines()) {
    final packageMatch = RegExp(r'^  ([A-Za-z0-9_]+):\s*$').firstMatch(line);
    if (packageMatch != null) {
      current = packageMatch.group(1);
      continue;
    }
    final versionMatch = RegExp(r'^    version: "?([^"\s]+)"?')
        .firstMatch(line);
    if (current != null && versionMatch != null) {
      final version = versionMatch.group(1)!;
      if (version != '0.0.0') {
        queries.add(_OsvQuery('Pub', current, version));
      }
      current = null;
    }
  }
  return queries;
}

Future<List<_OsvQuery>> _mavenQueries(File reportFile) async {
  if (!await reportFile.exists()) {
    throw FileSystemException(
      'Resolved Gradle dependency report is missing',
      reportFile.path,
    );
  }
  final queries = <_OsvQuery>[];
  for (final line in await reportFile.readAsLines()) {
    final value = line.trim();
    if (value.isEmpty) {
      continue;
    }
    final separator = value.lastIndexOf(':');
    if (separator <= 0 || separator == value.length - 1) {
      continue;
    }
    queries.add(
      _OsvQuery(
        'Maven',
        value.substring(0, separator),
        value.substring(separator + 1),
      ),
    );
  }
  return queries;
}

Future<List<_OsvFinding>> _queryOsv(List<_OsvQuery> queries) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 20);
  try {
    final request = await client.postUrl(
      Uri.parse('https://api.osv.dev/v1/querybatch'),
    );
    request.headers.contentType = ContentType.json;
    request.write(
      jsonEncode({
        'queries': [
          for (final query in queries)
            {
              'package': {'name': query.name, 'ecosystem': query.ecosystem},
              'version': query.version,
            },
        ],
      }),
    );
    final response = await request.close().timeout(const Duration(seconds: 60));
    final body = await utf8.decoder.bind(response).join();
    if (response.statusCode != HttpStatus.ok) {
      throw HttpException(
        'OSV returned HTTP ${response.statusCode}',
        uri: Uri.parse('https://api.osv.dev/v1/querybatch'),
      );
    }
    final decoded = jsonDecode(body);
    if (decoded is! Map || decoded['results'] is! List) {
      throw const FormatException('OSV response is invalid.');
    }
    final results = decoded['results']! as List;
    final findings = <_OsvFinding>[];
    for (
      var index = 0;
      index < queries.length && index < results.length;
      index++
    ) {
      final result = results[index];
      if (result is! Map || result['vulns'] is! List) {
        continue;
      }
      for (final advisory in result['vulns']! as List) {
        if (advisory is Map && advisory['id'] is String) {
          findings.add(_OsvFinding(queries[index], advisory['id']! as String));
        }
      }
    }
    return findings;
  } finally {
    client.close(force: true);
  }
}

String? _argumentValue(List<String> arguments, String name) {
  final index = arguments.indexOf(name);
  if (index < 0 || index + 1 >= arguments.length) {
    return null;
  }
  return arguments[index + 1];
}

final class _OsvQuery {
  const _OsvQuery(this.ecosystem, this.name, this.version);

  final String ecosystem;
  final String name;
  final String version;
}

final class _OsvFinding {
  const _OsvFinding(this.query, this.advisoryId);

  final _OsvQuery query;
  final String advisoryId;
}
