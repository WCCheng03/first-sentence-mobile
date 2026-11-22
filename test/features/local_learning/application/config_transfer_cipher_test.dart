import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/local_learning/application/config_transfer_cipher.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/config_transfer.dart';

const _keys = TransferApiKeys(
  llmProfiles: <String, String>{
    'openai': 'sk-openai-secret',
    'anthropic': 'sk-ant-secret',
  },
  voiceApiKey: 'voice-secret',
);

void main() {
  late ConfigTransferCipher cipher;

  setUp(() {
    cipher = _FastConfigTransferCipher();
  });

  test('round-trips LLM profile keys and the voice key', () async {
    final envelope = await cipher.encrypt(
      _keys,
      password: '  correct horse battery staple  ',
    );

    expect(envelope.algorithm, TransferEncryptedApiKeys.algorithmAes256Gcm);
    expect(envelope.kdf, TransferEncryptedApiKeys.kdfPbkdf2HmacSha256);
    expect(envelope.iterations, 1000);
    expect(base64Decode(envelope.salt), hasLength(16));
    expect(base64Decode(envelope.nonce), hasLength(12));

    final decodedEnvelope = TransferEncryptedApiKeys.fromJson(
      envelope.toJson(),
    );
    final decrypted = await cipher.decrypt(
      decodedEnvelope,
      password: 'correct horse battery staple',
    );

    expect(decrypted.llmProfiles, _keys.llmProfiles);
    expect(decrypted.voiceApiKey, _keys.voiceApiKey);
  });

  test('wrong password throws decryptionFailed', () async {
    final envelope = await cipher.encrypt(_keys, password: 'correct password');

    await expectLater(
      cipher.decrypt(envelope, password: 'wrong password'),
      throwsA(_cipherException('decryptionFailed')),
    );
  });

  test('tampered ciphertext throws decryptionFailed', () async {
    final envelope = await cipher.encrypt(_keys, password: 'correct password');
    final ciphertext = base64Decode(envelope.ciphertext);
    ciphertext[0] ^= 0x01;

    final tampered = _copyEnvelope(
      envelope,
      ciphertext: base64Encode(ciphertext),
    );

    await expectLater(
      cipher.decrypt(tampered, password: 'correct password'),
      throwsA(_cipherException('decryptionFailed')),
    );
  });

  test('uses fresh salts and nonces for every export', () async {
    final first = await cipher.encrypt(_keys, password: 'correct password');
    final second = await cipher.encrypt(_keys, password: 'correct password');

    expect(first.salt, isNot(second.salt));
    expect(first.nonce, isNot(second.nonce));
  });

  test(
    'production envelope reports the required metadata and iterations',
    () async {
      final productionCipher = ConfigTransferCipher();
      final envelope = await productionCipher.encrypt(
        _keys,
        password: 'correct password',
      );

      expect(productionCipher.iterations, 600000);
      expect(envelope.algorithm, 'AES-256-GCM');
      expect(envelope.kdf, 'PBKDF2-HMAC-SHA256');
      expect(envelope.iterations, 600000);
    },
  );

  test('malformed envelope throws invalidEnvelope', () async {
    final envelope = await cipher.encrypt(_keys, password: 'correct password');

    await expectLater(
      cipher.decrypt(
        _copyEnvelope(envelope, salt: 'not valid base64!'),
        password: 'correct password',
      ),
      throwsA(_cipherException('invalidEnvelope')),
    );
    await expectLater(
      cipher.decrypt(
        _copyEnvelope(
          envelope,
          ciphertext: base64Encode(List<int>.filled(16, 0)),
        ),
        password: 'correct password',
      ),
      throwsA(_cipherException('invalidEnvelope')),
    );
    await expectLater(
      cipher.decrypt(
        _copyEnvelope(envelope, algorithm: 'AES-128-GCM'),
        password: 'correct password',
      ),
      throwsA(_cipherException('invalidEnvelope')),
    );
  });

  test('excessive KDF iterations throw invalidEnvelope', () async {
    final envelope = await cipher.encrypt(_keys, password: 'correct password');

    await expectLater(
      cipher.decrypt(
        _copyEnvelope(envelope, iterations: 1000001),
        password: 'correct password',
      ),
      throwsA(_cipherException('invalidEnvelope')),
    );
  });

  test('empty trimmed passwords are rejected', () async {
    await expectLater(
      cipher.encrypt(_keys, password: '   '),
      throwsA(_cipherException('encryptionFailed')),
    );

    final envelope = await cipher.encrypt(_keys, password: 'correct password');
    await expectLater(
      cipher.decrypt(envelope, password: '\t\n'),
      throwsA(_cipherException('decryptionFailed')),
    );
  });
}

final class _FastConfigTransferCipher extends ConfigTransferCipher {
  @override
  int get iterations => 1000;
}

Matcher _cipherException(String code) {
  return isA<ConfigTransferCipherException>().having(
    (error) => error.code,
    'code',
    code,
  );
}

TransferEncryptedApiKeys _copyEnvelope(
  TransferEncryptedApiKeys source, {
  String? algorithm,
  String? kdf,
  int? iterations,
  String? salt,
  String? nonce,
  String? ciphertext,
}) {
  return TransferEncryptedApiKeys(
    algorithm: algorithm ?? source.algorithm,
    kdf: kdf ?? source.kdf,
    iterations: iterations ?? source.iterations,
    salt: salt ?? source.salt,
    nonce: nonce ?? source.nonce,
    ciphertext: ciphertext ?? source.ciphertext,
  );
}
