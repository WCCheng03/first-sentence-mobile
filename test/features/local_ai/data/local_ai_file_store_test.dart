import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_ai_file_store.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory root;
  late LocalAiFileStore store;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('local-ai-file-store-');
    store = LocalAiFileStore(root);
  });

  tearDown(() async {
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  });

  test(
    'audio path is isolated by space, session, message and sequence',
    () async {
      final relative = await store.writeAudioSegment(
        space: SpaceId.forUser(7),
        sessionId: 's1',
        messageId: 'm1',
        seq: 2,
        bytes: Uint8List.fromList([1, 2, 3]),
      );

      expect(relative, 'spaces/user_7/sessions/s1/audio/m1/000002.mp3');
      expect(await store.readRelative(relative), [1, 2, 3]);
    },
  );

  test('write leaves no partial final file when source write fails', () async {
    final failingStore = LocalAiFileStore(
      root,
      byteWriter: (_, __) async {
        throw const FileSystemException('injected write failure');
      },
    );

    await expectLater(
      failingStore.writeAudioSegment(
        space: SpaceId.guest(),
        sessionId: 's1',
        messageId: 'm1',
        seq: 1,
        bytes: Uint8List.fromList([1, 2, 3]),
      ),
      throwsA(isA<FileSystemException>()),
    );

    final target = File(
      p.join(
        root.path,
        'spaces',
        'guest',
        'sessions',
        's1',
        'audio',
        'm1',
        '000001.mp3',
      ),
    );
    expect(await target.exists(), isFalse);
    final files = await root
        .list(recursive: true, followLinks: false)
        .where((entity) => entity is File)
        .toList();
    expect(files, isEmpty);
  });

  test('staged clone sample commits into the space voice directory', () async {
    final staged = await store.stageImportSample(
      space: SpaceId.guest(),
      token: 'token-1',
      extension: 'wav',
      bytes: Uint8List.fromList([4, 5, 6]),
    );
    expect(staged, 'spaces/guest/imports/token-1.wav');

    final committed = await store.commitStagedSample(
      space: SpaceId.guest(),
      stagedPath: staged,
      assetId: 'asset-1',
      extension: 'wav',
    );

    expect(committed, 'spaces/guest/voices/asset-1.wav');
    expect(await store.readRelative(committed), [4, 5, 6]);
    expect(await store.resolveRelative(staged), isNull);
  });

  test('unsafe relative paths and extensions are rejected', () async {
    await expectLater(
      store.readRelative('../outside.mp3'),
      throwsArgumentError,
    );
    await expectLater(
      store.resolveRelative(p.join(root.path, 'outside.mp3')),
      throwsArgumentError,
    );
    await expectLater(
      store.writeCloneSample(
        space: SpaceId.guest(),
        assetId: 'asset-1',
        extension: 'm4a',
        bytes: Uint8List.fromList([1]),
      ),
      throwsArgumentError,
    );
    await expectLater(
      store.writeAudioSegment(
        space: SpaceId.guest(),
        sessionId: '../escape',
        messageId: 'message-1',
        seq: 1,
        bytes: Uint8List.fromList([1]),
      ),
      throwsArgumentError,
    );
  });

  test('commit only accepts staged files from the same space', () async {
    final userStaged = await store.stageImportSample(
      space: SpaceId.forUser(3),
      token: 'token-user',
      extension: 'mp3',
      bytes: Uint8List.fromList([1]),
    );

    await expectLater(
      store.commitStagedSample(
        space: SpaceId.guest(),
        stagedPath: userStaged,
        assetId: 'asset-1',
        extension: 'mp3',
      ),
      throwsArgumentError,
    );
  });

  test(
    'orphan cleanup preserves references and removes every other file',
    () async {
      final keep = await store.writeCloneSample(
        space: SpaceId.guest(),
        assetId: 'keep-asset',
        extension: 'mp3',
        bytes: Uint8List.fromList([1]),
      );
      await store.writeCloneSample(
        space: SpaceId.guest(),
        assetId: 'remove-asset',
        extension: 'mp3',
        bytes: Uint8List.fromList([2]),
      );

      final removed = await store.cleanupOrphans({keep});

      expect(removed, 1);
      expect(await store.resolveRelative(keep), isNotNull);
      expect(
        await store.resolveRelative('spaces/guest/voices/remove-asset.mp3'),
        isNull,
      );
    },
  );

  test('session file deletion is scoped to one session and space', () async {
    final first = await store.writeAudioSegment(
      space: SpaceId.guest(),
      sessionId: 'session-1',
      messageId: 'message-1',
      seq: 1,
      bytes: Uint8List.fromList([1]),
    );
    final second = await store.writeAudioSegment(
      space: SpaceId.guest(),
      sessionId: 'session-2',
      messageId: 'message-2',
      seq: 1,
      bytes: Uint8List.fromList([2]),
    );

    await store.deleteSessionFiles(
      space: SpaceId.guest(),
      sessionId: 'session-1',
    );

    expect(await store.resolveRelative(first), isNull);
    expect(await store.resolveRelative(second), isNotNull);
  });

  test('listFilesUnder reports files below a validated directory', () async {
    final first = await store.writeCloneSample(
      space: SpaceId.guest(),
      assetId: 'asset-a',
      extension: 'mp3',
      bytes: Uint8List.fromList([1]),
    );
    final second = await store.writeCloneSample(
      space: SpaceId.guest(),
      assetId: 'asset-b',
      extension: 'wav',
      bytes: Uint8List.fromList([2]),
    );

    expect(
      await store.listFilesUnder('spaces/guest/voices'),
      unorderedEquals([first, second]),
    );
  });

  group('writeUserRecording', () {
    test('maps wav mime to a safe per-message wav path', () async {
      final relative = await store.writeUserRecording(
        space: SpaceId.forUser(7),
        sessionId: 'session-1',
        messageId: 'message-1',
        mimeType: 'audio/wav',
        bytes: Uint8List.fromList([9, 8, 7]),
      );

      expect(
        relative,
        'spaces/user_7/sessions/session-1/audio/message-1/recording.wav',
      );
      expect(await store.readRelative(relative), [9, 8, 7]);
    });

    test(
      'maps other audio mimes and mime parameters to safe extensions',
      () async {
        final webm = await store.writeUserRecording(
          space: SpaceId.guest(),
          sessionId: 'session-1',
          messageId: 'message-1',
          mimeType: 'audio/webm;codecs=opus',
          bytes: Uint8List.fromList([1]),
        );
        final m4a = await store.writeUserRecording(
          space: SpaceId.guest(),
          sessionId: 'session-1',
          messageId: 'message-2',
          mimeType: 'audio/x-m4a',
          bytes: Uint8List.fromList([2]),
        );
        final unknown = await store.writeUserRecording(
          space: SpaceId.guest(),
          sessionId: 'session-1',
          messageId: 'message-3',
          mimeType: 'application/octet-stream',
          bytes: Uint8List.fromList([3]),
        );

        expect(
          webm,
          'spaces/guest/sessions/session-1/audio/message-1/recording.webm',
        );
        expect(
          m4a,
          'spaces/guest/sessions/session-1/audio/message-2/recording.m4a',
        );
        expect(
          unknown,
          'spaces/guest/sessions/session-1/audio/message-3/recording.bin',
        );
        expect(await store.readRelative(webm), [1]);
        expect(await store.readRelative(m4a), [2]);
        expect(await store.readRelative(unknown), [3]);
      },
    );

    test('leaves no partial file when the byte write fails', () async {
      final failingStore = LocalAiFileStore(
        root,
        byteWriter: (_, __) async {
          throw const FileSystemException('injected write failure');
        },
      );

      await expectLater(
        failingStore.writeUserRecording(
          space: SpaceId.guest(),
          sessionId: 'session-1',
          messageId: 'message-1',
          mimeType: 'audio/wav',
          bytes: Uint8List.fromList([1]),
        ),
        throwsA(isA<FileSystemException>()),
      );

      final files = await root
          .list(recursive: true, followLinks: false)
          .where((entity) => entity is File)
          .toList();
      expect(files, isEmpty);
    });

    test('rejects unsafe ids and empty mime types', () async {
      await expectLater(
        store.writeUserRecording(
          space: SpaceId.guest(),
          sessionId: '../escape',
          messageId: 'message-1',
          mimeType: 'audio/wav',
          bytes: Uint8List.fromList([1]),
        ),
        throwsArgumentError,
      );
      await expectLater(
        store.writeUserRecording(
          space: SpaceId.guest(),
          sessionId: 'session-1',
          messageId: 'message-1',
          mimeType: '',
          bytes: Uint8List.fromList([1]),
        ),
        throwsArgumentError,
      );
    });
  });
}
