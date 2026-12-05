import 'dart:async';

import 'package:first_sentence_mobile/features/local_ai/application/voice_key_controller.dart';
import 'package:flutter_test/flutter_test.dart';

VoiceKeyController _controller({
  Future<bool> Function()? hasKey,
  Future<String?> Function()? readKey,
  Future<void> Function(String key)? writeKey,
  Future<void> Function()? clearKey,
}) {
  return VoiceKeyController(
    hasKey: hasKey ?? () async => false,
    readKey: readKey ?? () async => null,
    writeKey: writeKey ?? (_) async {},
    clearKey: clearKey ?? () async {},
  );
}

void main() {
  test('distinguishes a missing key from an unreadable store', () async {
    final controller = _controller(hasKey: () async => false);
    await controller.load();
    expect(controller.state.availability, VoiceKeyAvailability.missing);
    expect(controller.state.errorMessage, isNull);

    final broken = _controller(hasKey: () async => throw StateError('broken'));
    await broken.load();
    expect(broken.state.availability, VoiceKeyAvailability.unreadable);
    expect(broken.state.errorMessage, '读取语音 Key 失败，请重试');
  });

  test('save and clear expose only their own busy state', () async {
    final gate = Completer<void>();
    String? written;
    final controller = _controller(
      hasKey: () async => written != null,
      writeKey: (key) async {
        await gate.future;
        written = key;
      },
      clearKey: () async => written = null,
    );

    final saving = controller.save('  secret  ');
    expect(controller.state.busy, isTrue);
    gate.complete();
    expect(await saving, isTrue);
    expect(written, 'secret');
    expect(controller.state.availability, VoiceKeyAvailability.ready);
    expect(controller.state.busy, isFalse);

    await controller.clear();
    expect(controller.state.availability, VoiceKeyAvailability.missing);
  });

  test('blank save and reveal do not mutate stored state', () async {
    var writes = 0;
    final controller = _controller(
      hasKey: () async => true,
      readKey: () async => 'visible-secret',
      writeKey: (_) async => writes++,
    );
    await controller.load();
    expect(await controller.save('   '), isFalse);
    expect(controller.state.availability, VoiceKeyAvailability.ready);
    expect(controller.state.errorMessage, '请输入语音 API Key');
    expect(writes, 0);

    final beforeReveal = controller.state;
    expect(await controller.readForReveal(), 'visible-secret');
    expect(controller.state, same(beforeReveal));
  });

  test('clear verification failure becomes unreadable', () async {
    var checks = 0;
    final controller = _controller(
      hasKey: () async {
        checks++;
        if (checks == 1) {
          return true;
        }
        throw StateError('verification failed');
      },
    );
    await controller.load();
    expect(controller.state.availability, VoiceKeyAvailability.ready);

    expect(await controller.clear(), isFalse);

    expect(controller.state.availability, VoiceKeyAvailability.unreadable);
    expect(controller.state.usable, isFalse);
  });

  test('save verification failure becomes unreadable', () async {
    var checks = 0;
    final controller = _controller(
      hasKey: () async {
        checks++;
        if (checks == 1) {
          return false;
        }
        throw StateError('verification failed');
      },
    );
    await controller.load();

    expect(await controller.save('secret'), isFalse);

    expect(controller.state.availability, VoiceKeyAvailability.unreadable);
    expect(controller.state.usable, isFalse);
  });

  test('mutations are ignored while initial key load is pending', () async {
    final gate = Completer<bool>();
    var checks = 0;
    var writes = 0;
    final controller = _controller(
      hasKey: () async {
        checks++;
        if (checks == 1) {
          return gate.future;
        }
        return true;
      },
      writeKey: (_) async => writes++,
    );

    final loading = controller.load();
    expect(controller.state.availability, VoiceKeyAvailability.loading);
    expect(await controller.save('secret'), isFalse);
    expect(writes, 0);

    gate.complete(true);
    await loading;
  });
}
