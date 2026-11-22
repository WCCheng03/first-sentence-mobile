import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/db/app_database_provider.dart';
import '../../local_ai/data/mimo_key_store.dart';
import '../../local_ai/data/mimo_service_config.dart';
import '../../local_ai/data/mimo_tts_client.dart';
import '../../local_ai/domain/space_id.dart';
import '../data/pronunciation_audio_file_store.dart';
import '../data/pronunciation_audio_repository.dart';
import 'mimo_word_pronouncer.dart';

enum WordPronunciationStatus { played, missingKey, failed, superseded }

class WordPronunciationResult {
  const WordPronunciationResult({required this.status, this.message});

  final WordPronunciationStatus status;
  final String? message;
}

/// Word playback contract for the learning session.
///
/// Implementations must never throw: pronunciation is an enhancement and a
/// missing or broken engine must not interrupt studying.
abstract interface class WordPronouncer {
  Future<WordPronunciationResult> speak(String text, {String? languageCode});

  Future<void> stop();
}

final pronunciationFileRootProvider = Provider<Directory>((ref) {
  throw UnimplementedError(
    'pronunciationFileRootProvider must be overridden by the app shell',
  );
});

final pronunciationTtsProvider = Provider<TtsSynthesizer>((ref) {
  final dio = Dio(
    BaseOptions(
      baseUrl: mimoServiceBaseUrl,
      connectTimeout: const Duration(seconds: 20),
      sendTimeout: const Duration(seconds: 20),
      receiveTimeout: const Duration(seconds: 60),
    ),
  );
  ref.onDispose(() => dio.close(force: true));
  return MimoTtsClient(dio);
});

final pronunciationKeyStoreProvider = Provider<MimoKeyStore>(
  (ref) => MimoKeyStore(FlutterSecureValueStore()),
);

final pronunciationAudioFileStoreProvider =
    Provider<PronunciationAudioFileStore>(
      (ref) =>
          PronunciationAudioFileStore(ref.watch(pronunciationFileRootProvider)),
    );

final pronunciationAudioRepositoryProvider =
    Provider<PronunciationAudioRepository>(
      (ref) => PronunciationAudioRepository(
        database: ref.watch(appDatabaseProvider),
        files: ref.watch(pronunciationAudioFileStoreProvider),
      ),
    );

final wordAudioPlayerProvider = Provider<WordAudioPlayer>((ref) {
  final player = JustAudioWordPlayer();
  ref.onDispose(() {
    unawaited(player.dispose());
  });
  return player;
});

final wordPronouncerProvider = Provider<WordPronouncer>((ref) {
  return MimoWordPronouncer(
    tts: ref.watch(pronunciationTtsProvider),
    keyStore: ref.watch(pronunciationKeyStoreProvider),
    repository: ref.watch(pronunciationAudioRepositoryProvider),
    files: ref.watch(pronunciationAudioFileStoreProvider),
    player: ref.watch(wordAudioPlayerProvider),
    space: SpaceId.guest(),
    clock: DateTime.now,
  );
});
