import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import '../domain/space_id.dart';

typedef LocalAiByteWriter = Future<void> Function(File file, Uint8List bytes);

class LocalAiFileStore {
  LocalAiFileStore(Directory root, {LocalAiByteWriter? byteWriter, Uuid? uuid})
    : _rootLoader = (() async => root),
      _byteWriter = byteWriter ?? _writeFlushed,
      _uuid = uuid ?? Uuid();

  LocalAiFileStore.forAppSupport({LocalAiByteWriter? byteWriter, Uuid? uuid})
    : _rootLoader = _loadApplicationSupportRoot,
      _byteWriter = byteWriter ?? _writeFlushed,
      _uuid = uuid ?? Uuid();

  final Future<Directory> Function() _rootLoader;
  final LocalAiByteWriter _byteWriter;
  final Uuid _uuid;
  Future<Directory>? _resolvedRoot;

  Future<String> writeCloneSample({
    required SpaceId space,
    required String assetId,
    required String extension,
    required Uint8List bytes,
  }) async {
    final relativePath = p.posix.join(
      'spaces',
      space.pathSegment,
      'voices',
      '${_safeSegment(assetId, 'assetId')}.${_normalizeExtension(extension)}',
    );
    await _writeAtomic(relativePath, bytes);
    return relativePath;
  }

  Future<Uint8List?> readRelative(String relativePath) async {
    final file = await resolveRelative(relativePath);
    return file?.readAsBytes();
  }

  Future<String> stageImportSample({
    required SpaceId space,
    required String token,
    required String extension,
    required Uint8List bytes,
  }) async {
    final relativePath = p.posix.join(
      'spaces',
      space.pathSegment,
      'imports',
      '${_safeSegment(token, 'token')}.${_normalizeExtension(extension)}',
    );
    await _writeAtomic(relativePath, bytes);
    return relativePath;
  }

  Future<String> commitStagedSample({
    required SpaceId space,
    required String stagedPath,
    required String assetId,
    required String extension,
  }) async {
    final normalizedStagedPath = _validateRelativePath(stagedPath);
    final importDirectory = p.posix.join(
      'spaces',
      space.pathSegment,
      'imports',
    );
    if (!normalizedStagedPath.startsWith('$importDirectory/')) {
      throw ArgumentError.value(
        stagedPath,
        'stagedPath',
        'staged sample does not belong to this space',
      );
    }

    final normalizedExtension = _normalizeExtension(extension);
    if (p.posix.extension(normalizedStagedPath).toLowerCase() !=
        '.$normalizedExtension') {
      throw ArgumentError.value(
        stagedPath,
        'stagedPath',
        'staged sample extension does not match',
      );
    }

    final stagedFile = File(await _resolveFsPath(normalizedStagedPath));
    if (!await stagedFile.exists()) {
      throw FileSystemException(
        'staged sample does not exist',
        stagedFile.path,
      );
    }

    final targetRelativePath = p.posix.join(
      'spaces',
      space.pathSegment,
      'voices',
      '${_safeSegment(assetId, 'assetId')}.$normalizedExtension',
    );
    final targetFile = File(await _resolveFsPath(targetRelativePath));
    await targetFile.parent.create(recursive: true);
    if (await targetFile.exists()) {
      await targetFile.delete();
    }
    await stagedFile.rename(targetFile.path);
    return targetRelativePath;
  }

  Future<String> writeAudioSegment({
    required SpaceId space,
    required String sessionId,
    required String messageId,
    required int seq,
    required Uint8List bytes,
  }) async {
    if (seq <= 0) {
      throw ArgumentError.value(seq, 'seq', 'must be positive');
    }
    final relativePath = p.posix.join(
      'spaces',
      space.pathSegment,
      'sessions',
      _safeSegment(sessionId, 'sessionId'),
      'audio',
      _safeSegment(messageId, 'messageId'),
      '${seq.toString().padLeft(6, '0')}.mp3',
    );
    await _writeAtomic(relativePath, bytes);
    return relativePath;
  }

  /// Persists the original user recording of one chat message under the
  /// message's audio directory. The MIME type is mapped to a whitelist
  /// extension so unknown recorder MIME values can never produce unsafe
  /// paths, and the write stays atomic (no partial final file).
  Future<String> writeUserRecording({
    required SpaceId space,
    required String sessionId,
    required String messageId,
    required String mimeType,
    required Uint8List bytes,
  }) async {
    if (mimeType.trim().isEmpty) {
      throw ArgumentError.value(mimeType, 'mimeType', 'must not be empty');
    }
    final relativePath = p.posix.join(
      'spaces',
      space.pathSegment,
      'sessions',
      _safeSegment(sessionId, 'sessionId'),
      'audio',
      _safeSegment(messageId, 'messageId'),
      'recording.${_recordingExtensionForMime(mimeType)}',
    );
    await _writeAtomic(relativePath, bytes);
    return relativePath;
  }

  Future<File?> resolveRelative(String relativePath) async {
    final file = File(await _resolveFsPath(relativePath));
    return await file.exists() ? file : null;
  }

  Future<void> deleteRelative(String relativePath) async {
    final file = File(await _resolveFsPath(relativePath));
    if (await file.exists()) {
      await file.delete();
    }
  }

  /// Copies one managed file without ever replacing an existing destination.
  ///
  /// Returns `true` only when this call created the destination. A missing
  /// source is an error, while an existing destination is reported as a
  /// conflict so callers can preserve both files.
  Future<bool> copyRelativeIfAbsent({
    required String sourceRelativePath,
    required String destinationRelativePath,
  }) async {
    final sourcePath = _validateRelativePath(sourceRelativePath);
    final destinationPath = _validateRelativePath(destinationRelativePath);
    if (sourcePath == destinationPath) {
      return false;
    }

    final source = File(await _resolveFsPath(sourcePath));
    if (!await source.exists()) {
      throw FileSystemException('source file does not exist', source.path);
    }
    final destination = File(await _resolveFsPath(destinationPath));
    if (await destination.exists()) {
      return false;
    }
    await destination.parent.create(recursive: true);

    final temporary = File(
      p.join(
        destination.parent.path,
        '.${p.basename(destination.path)}.${_uuid.v4()}.tmp',
      ),
    );
    try {
      await source.copy(temporary.path);
      if (await destination.exists()) {
        return false;
      }
      await temporary.rename(destination.path);
      return true;
    } on FileSystemException {
      if (await destination.exists()) {
        return false;
      }
      rethrow;
    } finally {
      if (await temporary.exists()) {
        await temporary.delete();
      }
    }
  }

  Future<void> deleteSessionFiles({
    required SpaceId space,
    required String sessionId,
  }) async {
    final relativePath = p.posix.join(
      'spaces',
      space.pathSegment,
      'sessions',
      _safeSegment(sessionId, 'sessionId'),
    );
    final directory = Directory(await _resolveFsPath(relativePath));
    if (await directory.exists()) {
      await directory.delete(recursive: true);
    }
  }

  Future<int> cleanupOrphans(Set<String> referencedRelativePaths) async {
    final references = referencedRelativePaths
        .map(_validateRelativePath)
        .toSet();
    final root = await _resolvedDirectory();
    if (!await root.exists()) {
      return 0;
    }

    var removed = 0;
    await for (final entity in root.list(recursive: true, followLinks: false)) {
      if (entity is! File) {
        continue;
      }
      final relativePath = p
          .relative(entity.path, from: root.path)
          .split(p.separator)
          .join('/');
      if (!references.contains(relativePath)) {
        await entity.delete();
        removed++;
      }
    }
    return removed;
  }

  Future<List<String>> listFilesUnder(String relativePath) async {
    final normalized = _validateRelativePath(relativePath);
    final targetPath = await _resolveFsPath(normalized);
    final targetType = await FileSystemEntity.type(targetPath);
    if (targetType == FileSystemEntityType.notFound) {
      return const [];
    }

    final root = await _resolvedDirectory();
    if (targetType == FileSystemEntityType.file) {
      return [
        p.relative(targetPath, from: root.path).split(p.separator).join('/'),
      ];
    }

    final files = <String>[];
    await for (final entity in Directory(
      targetPath,
    ).list(recursive: true, followLinks: false)) {
      if (entity is File) {
        files.add(
          p.relative(entity.path, from: root.path).split(p.separator).join('/'),
        );
      }
    }
    files.sort();
    return files;
  }

  Future<void> _writeAtomic(String relativePath, Uint8List bytes) async {
    final target = File(await _resolveFsPath(relativePath));
    await target.parent.create(recursive: true);
    final temporary = File(
      p.join(
        target.parent.path,
        '.${p.basename(target.path)}.${_uuid.v4()}.tmp',
      ),
    );
    try {
      await _byteWriter(temporary, bytes);
      if (await target.exists()) {
        await target.delete();
      }
      await temporary.rename(target.path);
    } catch (_) {
      if (await temporary.exists()) {
        await temporary.delete();
      }
      rethrow;
    }
  }

  Future<String> _resolveFsPath(String relativePath) async {
    final normalized = _validateRelativePath(relativePath);
    final root = await _resolvedDirectory();
    final rootPath = p.normalize(p.absolute(root.path));
    final targetPath = p.normalize(
      p.joinAll([rootPath, ...p.posix.split(normalized)]),
    );
    if (!p.isWithin(rootPath, targetPath)) {
      throw ArgumentError.value(
        relativePath,
        'relativePath',
        'path escapes the local AI root',
      );
    }
    return targetPath;
  }

  Future<Directory> _resolvedDirectory() {
    return _resolvedRoot ??= _loadRoot();
  }

  Future<Directory> _loadRoot() async {
    final root = await _rootLoader();
    final directory = Directory(p.normalize(p.absolute(root.path)));
    await directory.create(recursive: true);
    return directory;
  }

  String _validateRelativePath(String relativePath) {
    if (relativePath.isEmpty ||
        relativePath.contains('\u0000') ||
        relativePath.contains(':')) {
      throw ArgumentError.value(
        relativePath,
        'relativePath',
        'must be a safe relative path',
      );
    }
    final unified = relativePath.replaceAll('\\', '/');
    if (p.posix.isAbsolute(unified)) {
      throw ArgumentError.value(
        relativePath,
        'relativePath',
        'must not be absolute',
      );
    }
    final segments = unified.split('/');
    if (segments.any(
      (segment) => segment.isEmpty || segment == '.' || segment == '..',
    )) {
      throw ArgumentError.value(
        relativePath,
        'relativePath',
        'must not contain empty, current or parent segments',
      );
    }
    return segments.join('/');
  }

  String _safeSegment(String value, String name) {
    if (value.isEmpty ||
        value == '.' ||
        value == '..' ||
        value.contains('/') ||
        value.contains('\\') ||
        value.contains(':') ||
        value.contains('\u0000')) {
      throw ArgumentError.value(value, name, 'must be a safe path segment');
    }
    return value;
  }

  /// Maps a recording MIME type (optionally with parameters such as
  /// `audio/webm;codecs=opus`) to a safe, whitelisted file extension.
  /// Unknown types fall back to a neutral `bin` extension instead of
  /// trusting caller-controlled strings.
  String _recordingExtensionForMime(String mimeType) {
    final bare = mimeType.trim().toLowerCase().split(';').first.trim();
    switch (bare) {
      case 'audio/wav':
      case 'audio/x-wav':
      case 'audio/wave':
      case 'audio/vnd.wave':
        return 'wav';
      case 'audio/mpeg':
      case 'audio/mp3':
        return 'mp3';
      case 'audio/mp4':
      case 'audio/aac':
      case 'audio/m4a':
      case 'audio/x-m4a':
        return 'm4a';
      case 'audio/ogg':
      case 'application/ogg':
        return 'ogg';
      case 'audio/webm':
        return 'webm';
      default:
        return 'bin';
    }
  }

  String _normalizeExtension(String extension) {
    final normalized = extension.toLowerCase();
    if (normalized != 'mp3' && normalized != 'wav') {
      throw ArgumentError.value(
        extension,
        'extension',
        'only mp3 and wav are supported',
      );
    }
    return normalized;
  }
}

Future<void> _writeFlushed(File file, Uint8List bytes) async {
  await file.writeAsBytes(bytes, flush: true);
}

Future<Directory> _loadApplicationSupportRoot() async {
  try {
    final support = await getApplicationSupportDirectory();
    return Directory(p.join(support.path, 'local_ai'));
  } on MissingPluginException {
    return Directory.systemTemp.createTemp('langrage-files-');
  }
}
