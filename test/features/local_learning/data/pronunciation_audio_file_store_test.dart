import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/local_learning/data/pronunciation_audio_file_store.dart';

void main() {
  test('writes atomically under a two-level hash path', () async {
    final root = await Directory.systemTemp.createTemp('pronunciation-');
    addTearDown(() => root.delete(recursive: true));
    final store = PronunciationAudioFileStore(root);
    final relative = await store.write(
      cacheKey: 'ab${'c' * 62}',
      bytes: Uint8List.fromList([1, 2, 3]),
    );

    expect(relative, 'pronunciation/ab/ab${'c' * 62}.mp3');
    expect(await store.byteSize(relative), 3);
  });

  test('rejects paths that escape the root', () async {
    final root = await Directory.systemTemp.createTemp('pronunciation-');
    addTearDown(() => root.delete(recursive: true));
    final store = PronunciationAudioFileStore(root);

    await expectLater(store.resolve('../outside.mp3'), throwsArgumentError);
    await expectLater(store.resolve('C:/outside.mp3'), throwsArgumentError);
    await expectLater(
      store.resolve('pronunciation//outside.mp3'),
      throwsArgumentError,
    );
  });

  test('cleanup removes unreferenced files only', () async {
    final root = await Directory.systemTemp.createTemp('pronunciation-');
    addTearDown(() => root.delete(recursive: true));
    final store = PronunciationAudioFileStore(root);
    final keep = await store.write(
      cacheKey: 'aa${'0' * 62}',
      bytes: Uint8List.fromList([1]),
    );
    await store.write(
      cacheKey: 'bb${'0' * 62}',
      bytes: Uint8List.fromList([2]),
    );
    final unrelated = File('${root.path}/local_ai/chat.mp3');
    await unrelated.parent.create(recursive: true);
    await unrelated.writeAsBytes([3]);

    expect(await store.cleanupOrphans({keep}), 1);
    expect(await store.exists(keep), isTrue);
    expect(await unrelated.exists(), isTrue);
  });

  test('delete and missing-file byte size are safe', () async {
    final root = await Directory.systemTemp.createTemp('pronunciation-');
    addTearDown(() => root.delete(recursive: true));
    final store = PronunciationAudioFileStore(root);
    final relative = await store.write(
      cacheKey: 'cc${'0' * 62}',
      bytes: Uint8List.fromList([4, 5]),
    );

    await store.delete(relative);
    await store.delete(relative);

    expect(await store.exists(relative), isFalse);
    expect(await store.byteSize(relative), isNull);
    expect(await store.resolve(relative), isNull);
  });
}
