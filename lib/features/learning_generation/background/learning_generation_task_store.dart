import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../local_ai/data/mimo_key_store.dart';
import 'learning_generation_task_models.dart';

class LearningGenerationTaskCorruptException implements Exception {
  const LearningGenerationTaskCorruptException();
}

abstract interface class LearningGenerationTaskStore {
  Future<LearningGenerationTaskSnapshot?> readSnapshot();

  Future<void> writeSnapshot(LearningGenerationTaskSnapshot snapshot);

  Future<Uint8List?> readSourceBytes(String taskId);

  Future<void> writeSourceBytes(String taskId, Uint8List bytes);

  Future<void> deleteSourceBytes(String taskId);

  Future<ExpiredGenerationNotice?> readExpiredNotice();

  Future<void> writeExpiredNotice(ExpiredGenerationNotice notice);

  Future<void> clearExpiredNotice();

  Future<void> delete();
}

abstract interface class LearningGenerationTaskFileStore {
  Future<Uint8List?> readSnapshot();

  Future<void> writeSnapshot(Uint8List bytes);

  Future<Uint8List?> readSource(String taskId);

  Future<void> writeSource(String taskId, Uint8List bytes);

  Future<void> deleteSource(String taskId);

  Future<void> deleteDraft(String draftFileId);

  Future<Uint8List?> readExpiredNotice();

  Future<void> writeExpiredNotice(Uint8List bytes);

  Future<void> clearExpiredNotice();

  Future<void> delete();
}

abstract interface class LearningGenerationTaskKeyStore {
  Future<SecretKey> loadOrCreate();

  Future<void> delete();
}

class SecureLearningGenerationTaskKeyStore
    implements LearningGenerationTaskKeyStore {
  SecureLearningGenerationTaskKeyStore(this._secure);

  static const String _storageKey = 'learning_generation_task_key_v1';

  final SecureValueStore _secure;

  @override
  Future<SecretKey> loadOrCreate() async {
    final raw = await _secure.read(_storageKey);
    if (raw != null) {
      final bytes = base64Decode(raw);
      if (bytes.length == 32) {
        return SecretKeyData(bytes);
      }
    }
    final random = Random.secure();
    final bytes = List<int>.generate(32, (_) => random.nextInt(256));
    await _secure.write(_storageKey, base64Encode(bytes));
    return SecretKeyData(bytes);
  }

  @override
  Future<void> delete() => _secure.delete(_storageKey);
}

abstract interface class LearningGenerationTaskCipher {
  Future<Uint8List> encrypt(Uint8List clearText);

  Future<Uint8List> decrypt(Uint8List cipherText);

  Future<void> deleteKey();
}

class AesGcmLearningGenerationTaskCipher
    implements LearningGenerationTaskCipher {
  AesGcmLearningGenerationTaskCipher({required this._keys, AesGcm? algorithm})
    : _algorithm = algorithm ?? AesGcm.with256bits();

  final LearningGenerationTaskKeyStore _keys;
  final AesGcm _algorithm;

  @override
  Future<Uint8List> encrypt(Uint8List clearText) async {
    final key = await _keys.loadOrCreate();
    final box = await _algorithm.encrypt(clearText, secretKey: key);
    final envelope = <String, Object?>{
      'v': 1,
      'nonce': base64Encode(box.nonce),
      'cipherText': base64Encode(box.cipherText),
      'mac': base64Encode(box.mac.bytes),
    };
    return Uint8List.fromList(utf8.encode(jsonEncode(envelope)));
  }

  @override
  Future<Uint8List> decrypt(Uint8List cipherText) async {
    final decoded = jsonDecode(utf8.decode(cipherText));
    if (decoded is! Map || decoded['v'] != 1) {
      throw const LearningGenerationTaskCorruptException();
    }
    final nonce = base64Decode(decoded['nonce'] as String);
    final encrypted = base64Decode(decoded['cipherText'] as String);
    final mac = base64Decode(decoded['mac'] as String);
    final box = SecretBox(encrypted, nonce: nonce, mac: Mac(mac));
    final clear = await _algorithm.decrypt(
      box,
      secretKey: await _keys.loadOrCreate(),
    );
    return Uint8List.fromList(clear);
  }

  @override
  Future<void> deleteKey() => _keys.delete();
}

class EncryptedLearningGenerationTaskStore
    implements LearningGenerationTaskStore {
  EncryptedLearningGenerationTaskStore({
    required this._files,
    required this._cipher,
  });

  final LearningGenerationTaskFileStore _files;
  final LearningGenerationTaskCipher _cipher;

  @override
  Future<LearningGenerationTaskSnapshot?> readSnapshot() async {
    final bytes = await _files.readSnapshot();
    if (bytes == null) {
      return null;
    }
    try {
      final clear = await _cipher.decrypt(bytes);
      final decoded = jsonDecode(utf8.decode(clear));
      if (decoded is! Map) {
        throw const LearningGenerationTaskCorruptException();
      }
      return LearningGenerationTaskSnapshot.fromJson(
        decoded.cast<String, Object?>(),
      );
    } on LearningGenerationTaskCorruptException {
      rethrow;
    } catch (_) {
      // Corrupt ciphertext or a snapshot that fails JSON/migration parsing is
      // surfaced as a safe error. The original encrypted bytes, source, draft
      // and key are preserved: only an explicit user action may delete them.
      throw const LearningGenerationTaskCorruptException();
    }
  }

  @override
  Future<void> writeSnapshot(LearningGenerationTaskSnapshot snapshot) async {
    final clear = Uint8List.fromList(
      utf8.encode(jsonEncode(snapshot.toJson())),
    );
    await _files.writeSnapshot(await _cipher.encrypt(clear));
  }

  @override
  Future<Uint8List?> readSourceBytes(String taskId) async {
    final bytes = await _files.readSource(taskId);
    if (bytes == null) {
      return null;
    }
    try {
      return await _cipher.decrypt(bytes);
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> writeSourceBytes(String taskId, Uint8List bytes) async {
    await _files.writeSource(taskId, await _cipher.encrypt(bytes));
  }

  @override
  Future<void> deleteSourceBytes(String taskId) => _files.deleteSource(taskId);

  @override
  Future<ExpiredGenerationNotice?> readExpiredNotice() async {
    final bytes = await _files.readExpiredNotice();
    if (bytes == null) {
      return null;
    }
    try {
      final clear = await _cipher.decrypt(bytes);
      final decoded = jsonDecode(utf8.decode(clear));
      if (decoded is! Map) {
        return null;
      }
      return ExpiredGenerationNotice.fromJson(decoded.cast<String, Object?>());
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> writeExpiredNotice(ExpiredGenerationNotice notice) async {
    final clear = Uint8List.fromList(utf8.encode(jsonEncode(notice.toJson())));
    await _files.writeExpiredNotice(await _cipher.encrypt(clear));
  }

  @override
  Future<void> clearExpiredNotice() => _files.clearExpiredNotice();

  @override
  Future<void> delete() async {
    await _deleteReferencedDraftBestEffort();
    await _files.delete();
    await _cipher.deleteKey();
  }

  Future<void> _deleteReferencedDraftBestEffort() async {
    try {
      final bytes = await _files.readSnapshot();
      if (bytes == null) {
        return;
      }
      final decoded = jsonDecode(utf8.decode(await _cipher.decrypt(bytes)));
      if (decoded is Map && decoded['draftFileId'] is String) {
        await _files.deleteDraft(decoded['draftFileId'] as String);
      }
    } catch (_) {
      // The full file-store delete below is still the fallback cleanup path.
    }
  }
}

/// Production file store under app-private support storage.
class FileLearningGenerationTaskFileStore
    implements LearningGenerationTaskFileStore {
  FileLearningGenerationTaskFileStore({
    Future<Directory> Function()? directoryProvider,
  }) : _directoryProvider = directoryProvider ?? _defaultDirectory;

  final Future<Directory> Function() _directoryProvider;

  static Future<Directory> _defaultDirectory() async {
    final base = await getApplicationSupportDirectory();
    final directory = Directory(p.join(base.path, 'learning_generation'));
    await directory.create(recursive: true);
    return directory;
  }

  Future<Directory> _directory() => _directoryProvider();

  String _sourceName(String taskId) {
    final safe = taskId.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    return 'source_$safe.bin';
  }

  String _draftName(String draftFileId) {
    final safe = draftFileId.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    return 'draft_$safe.bin';
  }

  @override
  Future<Uint8List?> readSnapshot() async {
    final file = File(p.join((await _directory()).path, 'task_snapshot.bin'));
    return file.existsSync() ? file.readAsBytes() : null;
  }

  @override
  Future<void> writeSnapshot(Uint8List bytes) async {
    await _writeAtomic(
      p.join((await _directory()).path, 'task_snapshot.bin'),
      bytes,
    );
  }

  @override
  Future<Uint8List?> readSource(String taskId) async {
    final file = File(p.join((await _directory()).path, _sourceName(taskId)));
    return file.existsSync() ? file.readAsBytes() : null;
  }

  @override
  Future<void> writeSource(String taskId, Uint8List bytes) async {
    await _writeAtomic(
      p.join((await _directory()).path, _sourceName(taskId)),
      bytes,
    );
  }

  @override
  Future<void> deleteSource(String taskId) async {
    final file = File(p.join((await _directory()).path, _sourceName(taskId)));
    if (await file.exists()) {
      await file.delete();
    }
  }

  @override
  Future<void> deleteDraft(String draftFileId) async {
    final file = File(
      p.join((await _directory()).path, _draftName(draftFileId)),
    );
    if (await file.exists()) {
      await file.delete();
    }
  }

  @override
  Future<Uint8List?> readExpiredNotice() async {
    final file = File(p.join((await _directory()).path, 'expired_notice.bin'));
    return file.existsSync() ? file.readAsBytes() : null;
  }

  @override
  Future<void> writeExpiredNotice(Uint8List bytes) async {
    await _writeAtomic(
      p.join((await _directory()).path, 'expired_notice.bin'),
      bytes,
    );
  }

  @override
  Future<void> clearExpiredNotice() async {
    final file = File(p.join((await _directory()).path, 'expired_notice.bin'));
    if (await file.exists()) {
      await file.delete();
    }
  }

  @override
  Future<void> delete() async {
    final directory = await _directory();
    for (final file in directory.listSync()) {
      if (file is File &&
          (p.basename(file.path).startsWith('task_snapshot.bin') ||
              p.basename(file.path).startsWith('source_') ||
              p.basename(file.path).startsWith('draft_'))) {
        await file.delete();
      }
    }
  }

  final Map<String, Future<void>> _writeQueues = {};

  Future<void> _writeAtomic(String path, Uint8List bytes) {
    final previous = _writeQueues[path] ?? Future<void>.value();
    final operation = previous.then(
      (_) => _writeAtomicNow(path, bytes),
      onError: (Object _, StackTrace __) => _writeAtomicNow(path, bytes),
    );
    _writeQueues[path] = operation;
    return operation.whenComplete(() {
      if (identical(_writeQueues[path], operation)) {
        _writeQueues.remove(path);
      }
    });
  }

  Future<void> _writeAtomicNow(String path, Uint8List bytes) async {
    final suffix =
        '${DateTime.now().microsecondsSinceEpoch}.${Random.secure().nextInt(1 << 32)}';
    final temp = File('$path.$suffix.tmp');
    await temp.writeAsBytes(bytes, flush: true);
    try {
      await temp.rename(path);
    } on FileSystemException {
      final target = File(path);
      if (await target.exists()) {
        try {
          await target.delete();
        } on FileSystemException {
          // Another concurrent writer may have already replaced the target.
        }
      }
      if (await temp.exists()) {
        await temp.rename(path);
      }
    }
  }
}
