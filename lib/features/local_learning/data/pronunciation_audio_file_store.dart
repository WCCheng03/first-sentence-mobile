import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

typedef PronunciationByteWriter = Future<void> Function(
  File file,
  Uint8List bytes,
);

/// Application-private storage for generated pronunciation MP3 files.
///
/// Only files below `pronunciation/` belong to this store. The sibling
/// `local_ai` directory is never traversed or cleaned here.
class PronunciationAudioFileStore {
  PronunciationAudioFileStore(
    Directory root, {
    PronunciationByteWriter? byteWriter,
    Uuid? uuid,
  }) : _rootLoader = (() async => root),
       _byteWriter = byteWriter ?? _writeFlushed,
       _uuid = uuid ?? Uuid();

  PronunciationAudioFileStore.forAppSupport({
    PronunciationByteWriter? byteWriter,
    Uuid? uuid,
  }) : _rootLoader = _loadApplicationSupportRoot,
       _byteWriter = byteWriter ?? _writeFlushed,
       _uuid = uuid ?? Uuid();

  final Future<Directory> Function() _rootLoader;
  final PronunciationByteWriter _byteWriter;
  final Uuid _uuid;
  Future<Directory>? _resolvedRoot;

  static const String pronunciationDirectory = 'pronunciation';

  /// Writes [bytes] to a temporary file and atomically renames it into place.
  Future<String> write({
    required String cacheKey,
    required Uint8List bytes,
  }) async {
    final key = _validateCacheKey(cacheKey);
    final relativePath = p.posix.join(
      pronunciationDirectory,
      key.substring(0, 2),
      '$key.mp3',
    );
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
      // Replace atomically instead of deleting first, so a concurrent reader
      // never observes a missing file between delete and rename.
      await temporary.rename(target.path);
    } catch (_) {
      if (await temporary.exists()) {
        await temporary.delete();
      }
      rethrow;
    }
    return relativePath;
  }

  Future<bool> exists(String relativePath) async {
    return await resolve(relativePath) != null;
  }

  Future<int?> byteSize(String relativePath) async {
    final file = await resolve(relativePath);
    return file?.length();
  }

  Future<File?> resolve(String relativePath) async {
    final file = File(await _resolveFsPath(relativePath));
    return await file.exists() ? file : null;
  }

  Future<void> delete(String relativePath) async {
    final file = File(await _resolveFsPath(relativePath));
    if (await file.exists()) {
      await file.delete();
    }
  }

  /// Removes files under `pronunciation/` that are absent from [referenced].
  Future<int> cleanupOrphans(Set<String> referencedRelativePaths) async {
    final references = referencedRelativePaths
        .map(_validateRelativePath)
        .toSet();
    final root = await _resolvedDirectory();
    final directory = Directory(
      p.joinAll([root.path, ...p.posix.split(pronunciationDirectory)]),
    );
    if (!await directory.exists()) {
      return 0;
    }

    var removed = 0;
    await for (final entity in directory.list(
      recursive: true,
      followLinks: false,
    )) {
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

  Future<Directory> rootDirectory() => _resolvedDirectory();

  Future<Directory> _resolvedDirectory() {
    return _resolvedRoot ??= _loadRoot();
  }

  Future<Directory> _loadRoot() async {
    final root = await _rootLoader();
    final directory = Directory(p.normalize(p.absolute(root.path)));
    await directory.create(recursive: true);
    return directory;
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
        'path escapes the pronunciation root',
      );
    }
    return targetPath;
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

  String _validateCacheKey(String cacheKey) {
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(cacheKey)) {
      throw ArgumentError.value(
        cacheKey,
        'cacheKey',
        'must be a lowercase SHA-256 hex string',
      );
    }
    return cacheKey;
  }
}

Future<void> _writeFlushed(File file, Uint8List bytes) async {
  await file.writeAsBytes(bytes, flush: true);
}

Future<Directory> _loadApplicationSupportRoot() async {
  try {
    final support = await getApplicationSupportDirectory();
    return Directory(p.join(support.path, 'learning_audio'));
  } on MissingPluginException {
    return Directory.systemTemp.createTemp('langrage-pronunciation-');
  }
}
