import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'generated_draft_codec.dart';
import 'learning_generation_task_store.dart';

export 'generated_draft_codec.dart';

/// Stable draft file identifier referenced by the active task snapshot.
///
/// Only one generation task may be active at a time, so a stable id lets the
/// task cleanup path remove the same encrypted draft without coupling the draft
/// store to task snapshot writes.
const String activeGeneratedDraftFileId = 'working';

/// Outcome of reading the encrypted work draft.
class GeneratedDraftReadResult {
  const GeneratedDraftReadResult({
    this.draft,
    this.corruptDraftRemoved = false,
  });

  final StoredGeneratedDraft? draft;

  /// True when a stored draft existed but was unreadable and was removed; the
  /// caller fell back to the task snapshot and must surface a safe notice.
  final bool corruptDraftRemoved;
}

abstract interface class GeneratedDraftStore {
  Future<GeneratedDraftReadResult> read();

  Future<void> write(StoredGeneratedDraft draft);

  Future<void> delete();
}

abstract interface class GeneratedDraftFileStore {
  Future<Uint8List?> read();

  Future<void> write(Uint8List bytes);

  Future<void> delete();
}

/// Encrypts generated drafts with the task cipher and never deletes its key.
class EncryptedGeneratedDraftStore implements GeneratedDraftStore {
  EncryptedGeneratedDraftStore({
    required this.files,
    required this.cipher,
    this.codec = const GeneratedDraftJsonCodec(),
  });

  final GeneratedDraftFileStore files;
  final LearningGenerationTaskCipher cipher;
  final GeneratedDraftJsonCodec codec;

  @override
  Future<GeneratedDraftReadResult> read() async {
    final bytes = await files.read();
    if (bytes == null) {
      return const GeneratedDraftReadResult();
    }
    try {
      final clear = await cipher.decrypt(bytes);
      final root = codec.decodeJson(utf8.decode(clear));
      return GeneratedDraftReadResult(draft: codec.decode(root));
    } catch (_) {
      try {
        await files.delete();
      } catch (_) {
        // A corrupt draft is never surfaced as editable content.
      }
      // The safe fallback continues from the task snapshot, but the user is
      // told that the latest draft could not be restored.
      return const GeneratedDraftReadResult(corruptDraftRemoved: true);
    }
  }

  @override
  Future<void> write(StoredGeneratedDraft draft) async {
    final clear = Uint8List.fromList(
      utf8.encode(jsonEncode(codec.encode(draft))),
    );
    await files.write(await cipher.encrypt(clear));
  }

  @override
  Future<void> delete() => files.delete();
}

/// Debounces draft writes so rapid editor updates coalesce into one save.
class GeneratedDraftAutosave {
  GeneratedDraftAutosave({
    required this.store,
    this.debounce = const Duration(milliseconds: 500),
    this.onError,
  });

  final GeneratedDraftStore store;
  final Duration debounce;
  final void Function(Object error, StackTrace stackTrace)? onError;

  Timer? _timer;
  int _timerGeneration = 0;
  StoredGeneratedDraft? _pending;
  Future<void> _writeChain = Future<void>.value();
  Future<void> _barrierChain = Future<void>.value();
  _AutosaveFailure? _failure;
  bool _disposed = false;
  Future<void>? _closeFuture;
  int _activeWrites = 0;

  void schedule(StoredGeneratedDraft draft) {
    if (_disposed) {
      throw StateError('Cannot schedule a draft after autosave disposal.');
    }
    _pending = draft;
    _timer?.cancel();
    final generation = ++_timerGeneration;
    _timer = Timer(debounce, () {
      if (_disposed || generation != _timerGeneration) {
        return;
      }
      _timer = null;
      _enqueuePending();
    });
  }

  /// Cancels the debounce and waits until no draft or write remains pending.
  ///
  /// Barriers are serialized with each other and with [flush]. A draft
  /// scheduled while an earlier write is in flight is drained by the same
  /// barrier before it completes.
  Future<void> barrier() {
    final operation = _barrierChain.then((_) => _drainUntilSettled());
    _barrierChain = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    return operation;
  }

  /// Settles all draft work and surfaces the most recent write failure.
  Future<void> flush() async {
    await barrier();
    final failure = _failure;
    _failure = null;
    if (failure != null) {
      Error.throwWithStackTrace(failure.error, failure.stackTrace);
    }
  }

  Future<void> _drainUntilSettled() async {
    while (true) {
      _timerGeneration++;
      _timer?.cancel();
      _timer = null;
      final draft = _pending;
      _pending = null;
      if (draft != null) {
        _enqueue(draft);
      }

      final chain = _writeChain;
      await chain;
      if (_pending == null && identical(chain, _writeChain)) {
        return;
      }
    }
  }

  void _enqueuePending() {
    final draft = _pending;
    _pending = null;
    if (draft != null) {
      _enqueue(draft);
    }
  }

  void _enqueue(StoredGeneratedDraft draft) {
    _activeWrites++;
    _writeChain = _writeChain.then((_) async {
      try {
        await store.write(draft);
      } catch (error, stackTrace) {
        _failure = _AutosaveFailure(error, stackTrace);
        onError?.call(error, stackTrace);
      } finally {
        _activeWrites--;
      }
    });
  }

  /// Permanently rejects new writes, then waits for all pending work to settle.
  Future<void> close() {
    final existing = _closeFuture;
    if (existing != null) {
      return existing;
    }
    _disposed = true;
    _timerGeneration++;
    _timer?.cancel();
    _timer = null;
    final operation = barrier();
    _closeFuture = operation;
    return operation;
  }

  /// Fails closed without starting background work. Callers that need pending
  /// work saved must await [close] before disposal.
  void dispose() {
    if (_disposed) {
      return;
    }
    if (_pending != null || _activeWrites > 0) {
      throw StateError('close() must be awaited before autosave disposal.');
    }
    _disposed = true;
    _timerGeneration++;
    _timer?.cancel();
    _timer = null;
  }
}

/// Production encrypted draft file under the same app-private task directory.
class FileGeneratedDraftFileStore implements GeneratedDraftFileStore {
  FileGeneratedDraftFileStore({
    this.draftFileId = activeGeneratedDraftFileId,
    Future<Directory> Function()? directoryProvider,
  }) : _directoryProvider = directoryProvider ?? _defaultDirectory;

  final String draftFileId;
  final Future<Directory> Function() _directoryProvider;

  static Future<Directory> _defaultDirectory() async {
    final base = await getApplicationSupportDirectory();
    final directory = Directory(p.join(base.path, 'learning_generation'));
    await directory.create(recursive: true);
    return directory;
  }

  String _fileName() {
    final safe = draftFileId.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    return 'draft_$safe.bin';
  }

  Future<File> _file() async {
    return File(p.join((await _directoryProvider()).path, _fileName()));
  }

  @override
  Future<Uint8List?> read() async {
    final file = await _file();
    return await file.exists() ? file.readAsBytes() : null;
  }

  @override
  Future<void> write(Uint8List bytes) async {
    await _writeAtomic((await _file()).path, bytes);
  }

  @override
  Future<void> delete() async {
    final file = await _file();
    if (await file.exists()) {
      await file.delete();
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

class _AutosaveFailure {
  const _AutosaveFailure(this.error, this.stackTrace);

  final Object error;
  final StackTrace stackTrace;
}
