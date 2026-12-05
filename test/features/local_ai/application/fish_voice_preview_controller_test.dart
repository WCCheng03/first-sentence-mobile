import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart' as app_db;
import 'package:first_sentence_mobile/features/local_ai/application/fish_voice_preview_controller.dart';
import 'package:first_sentence_mobile/features/local_ai/data/fish_tts_client.dart';
import 'package:first_sentence_mobile/features/local_ai/data/fish_tts_key_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/fish_tts_settings_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/tts_provider.dart';

import '../../../support/fakes.dart';
import '../../../support/local_ai_fakes.dart';

const int _validMp3FrameLength = 417;
final Uint8List _validMp3Frame = Uint8List(_validMp3FrameLength)
  ..setRange(0, 4, [0xff, 0xfb, 0x90, 0x64]);
final Uint8List _validMp3Bytes = Uint8List.fromList([
  0x49,
  0x44,
  0x33,
  0x04,
  0x00,
  0x00,
  0x00,
  0x00,
  0x00,
  0x00,
  ..._validMp3Frame,
]);

ResponseBody _audioBody(List<int> bytes) {
  return ResponseBody.fromBytes(
    bytes,
    200,
    headers: {
      Headers.contentTypeHeader: ['audio/mpeg'],
    },
  );
}

ResponseBody _failedBody(int statusCode, String body) {
  return ResponseBody.fromString(
    body,
    statusCode,
    headers: {
      Headers.contentTypeHeader: [Headers.jsonContentType],
    },
  );
}

class _Fixture {
  _Fixture({
    required this.root,
    required this.database,
    required this.settings,
    required this.keyStore,
    required this.adapter,
    required this.audio,
    required this.controller,
  });

  static Future<_Fixture> create({
    Future<ResponseBody> Function(RequestOptions)? handler,
    RecordingAudioOutput? audio,
  }) async {
    final root = await Directory.systemTemp.createTemp('fish-preview-');
    final database = app_db.AppDatabase.forTesting(NativeDatabase.memory());
    final settings = FishTtsSettingsRepository(database);
    final secureStore = MemorySecureValueStore();
    final keyStore = FishTtsKeyStore(secureStore);
    final adapter = RecordingAdapter(
      handler ?? ((_) async => _audioBody(_validMp3Bytes)),
    );
    final output = audio ?? RecordingAudioOutput();
    final controller = FishVoicePreviewController(
      space: SpaceId.guest(),
      settings: settings,
      keyStore: keyStore,
      client: FishTtsClient(testDio(adapter)),
      audioOutput: output,
      tempDirectory: () => root,
      clock: () => DateTime.utc(2026, 12, 5, 12),
    );
    return _Fixture(
      root: root,
      database: database,
      settings: settings,
      keyStore: keyStore,
      adapter: adapter,
      audio: output,
      controller: controller,
    );
  }

  final Directory root;
  final app_db.AppDatabase database;
  final FishTtsSettingsRepository settings;
  final FishTtsKeyStore keyStore;
  final RecordingAdapter adapter;
  final RecordingAudioOutput audio;
  final FishVoicePreviewController controller;

  Future<void> close({bool disposeController = true}) async {
    if (disposeController) {
      controller.dispose();
    }
    await database.close();
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  }

  Future<void> configure({FishTtsModel model = FishTtsModel.s3ProFree}) async {
    await settings.save(SpaceId.guest(), FishTtsSettings(model: model));
    await keyStore.write(SpaceId.guest(), 'fish-key');
  }
}

void main() {
  group('FishVoicePreviewController', () {
    test('previews on demand with the fixed text and global model', () async {
      final audio = RecordingAudioOutput(gateFirst: true);
      final fixture = await _Fixture.create(audio: audio);
      addTearDown(fixture.close);
      await fixture.configure();

      final pending = fixture.controller.preview('ref-alpha');
      await audio.firstStarted.future;

      expect(fixture.controller.state.previewing, isTrue);
      expect(fixture.controller.state.previewingReferenceId, 'ref-alpha');
      expect(fixture.controller.state.succeededReferenceId, isNull);
      fixture.controller.clear();
      expect(fixture.controller.state.previewingReferenceId, 'ref-alpha');

      audio.releaseFirst();
      expect(await pending, isTrue);

      expect(
        fixture.adapter.lastJsonBody['text'],
        '你好，这是我的声音。Hello, this is my voice.',
      );
      expect(
        fixture.adapter.lastOptions.headers['model'],
        FishTtsModel.s3ProFree.wireId,
      );
      expect(fixture.adapter.lastJsonBody['reference_id'], 'ref-alpha');
      expect(audio.paths, hasLength(1));
      expect(fixture.controller.state.succeededReferenceId, 'ref-alpha');
      expect(fixture.controller.state.errorMessage, isNull);
      expect(fixture.controller.state.previewing, isFalse);

      fixture.controller.clear();
      expect(fixture.controller.state.succeededReferenceId, isNull);
      expect(fixture.controller.state.errorMessage, isNull);
    });

    test('missing key fails clearly without calling Fish', () async {
      final fixture = await _Fixture.create();
      addTearDown(fixture.close);

      final result = await fixture.controller.preview('ref-alpha');

      expect(result, isFalse);
      expect(fixture.adapter.requests, isEmpty);
      expect(
        fixture.controller.state.errorMessage,
        '请先在 AI 服务设置中保存 Fish Audio API Key',
      );
    });

    test(
      'TtsException is propagated safely and clears the old temp file',
      () async {
        var calls = 0;
        final fixture = await _Fixture.create(
          handler: (_) async {
            calls++;
            if (calls == 1) {
              return _audioBody(_validMp3Bytes);
            }
            return _failedBody(402, '{"upstream":"body must not leak"}');
          },
        );
        addTearDown(fixture.close);
        await fixture.configure();

        expect(await fixture.controller.preview('ref-alpha'), isTrue);
        final firstPath = fixture.audio.paths.single;
        expect(await File(firstPath).exists(), isTrue);

        final result = await fixture.controller.preview('ref-beta');

        expect(result, isFalse);
        expect(
          fixture.controller.state.errorMessage,
          'Fish Audio 余额不足或当前模型无可用额度',
        );
        expect(
          fixture.controller.state.errorMessage,
          isNot(contains('body must not leak')),
        );
        expect(await File(firstPath).exists(), isFalse);
      },
    );

    test('invalid reference id clears the previous temp file', () async {
      final fixture = await _Fixture.create();
      addTearDown(fixture.close);
      await fixture.configure();

      expect(await fixture.controller.preview('ref-alpha'), isTrue);
      final path = fixture.audio.paths.single;
      expect(await File(path).exists(), isTrue);

      final result = await fixture.controller.preview('   ');

      expect(result, isFalse);
      expect(
        fixture.controller.state.errorMessage,
        'Fish Audio reference_id 不能为空',
      );
      expect(await File(path).exists(), isFalse);
      expect(fixture.adapter.requests, hasLength(1));
    });

    test(
      'dispose during invalid reference cleanup does not update state',
      () async {
        final fixture = await _Fixture.create();
        addTearDown(() => fixture.close(disposeController: false));
        await fixture.configure();

        expect(await fixture.controller.preview('ref-alpha'), isTrue);
        final path = fixture.audio.paths.single;
        expect(await File(path).exists(), isTrue);

        final observedErrors = <String?>[];
        fixture.controller.addListener((state) {
          observedErrors.add(state.errorMessage);
        });

        final pending = fixture.controller.preview('   ');
        fixture.controller.dispose();

        expect(await pending, isFalse);
        await Future<void>.delayed(Duration.zero);
        expect(observedErrors, everyElement(isNull));
        expect(observedErrors, isNot(contains('Fish Audio reference_id 不能为空')));
      },
    );

    test(
      'dispose stops gated playback before deleting its temp file',
      () async {
        final audio = RecordingAudioOutput(gateFirst: true);
        final fixture = await _Fixture.create(audio: audio);
        addTearDown(() => fixture.close(disposeController: false));
        await fixture.configure();

        final pending = fixture.controller.preview('ref-alpha');
        await audio.firstStarted.future;
        final path = audio.paths.single;
        expect(await File(path).exists(), isTrue);

        fixture.controller.dispose();
        audio.releaseFirst();

        expect(await pending, isFalse);
        await _waitUntil(() async => audio.stopCount == 1);
        await _waitUntil(() async => !await File(path).exists());
        expect(audio.stopCount, 1);
      },
    );

    test(
      'stop drops a late playback result and clears preview state',
      () async {
        final audio = RecordingAudioOutput(gateFirst: true);
        final fixture = await _Fixture.create(audio: audio);
        addTearDown(fixture.close);
        await fixture.configure();

        final pending = fixture.controller.preview('ref-alpha');
        await audio.firstStarted.future;
        final path = audio.paths.single;

        await fixture.controller.stop();
        audio.releaseFirst();

        expect(await pending, isFalse);
        expect(fixture.controller.state.previewing, isFalse);
        expect(fixture.controller.state.succeededReferenceId, isNull);
        expect(audio.stopCount, greaterThanOrEqualTo(1));
        await _waitUntil(() async => !await File(path).exists());
      },
    );

    test('dispose removes the latest temp MP3 file', () async {
      final fixture = await _Fixture.create();
      addTearDown(() => fixture.close(disposeController: false));
      await fixture.configure();

      expect(await fixture.controller.preview('ref-alpha'), isTrue);
      final path = fixture.audio.paths.single;
      expect(await File(path).exists(), isTrue);

      fixture.controller.dispose();

      await _waitUntil(() async => !await File(path).exists());
      expect(await File(path).exists(), isFalse);
    });
  });
}

Future<void> _waitUntil(Future<bool> Function() condition) async {
  final deadline = DateTime.now().add(const Duration(seconds: 2));
  while (DateTime.now().isBefore(deadline)) {
    if (await condition()) {
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  fail('condition was not met before timeout');
}
