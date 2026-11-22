import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import '../domain/config_transfer.dart';

/// Encrypts and decrypts the API-key bundle embedded in a config transfer.
///
/// The envelope's [TransferEncryptedApiKeys.ciphertext] field contains the
/// AES-GCM ciphertext followed by its 16-byte authentication tag, encoded as
/// standard base64. The salt and nonce use standard base64 as well.
class ConfigTransferCipher {
  ConfigTransferCipher();

  static const int saltLength = 16;
  static const int nonceLength = 12;

  /// Fixed application-level key material for passwordless API-key transfer.
  ///
  /// This is deliberately NOT a user secret: the same constant ships with the
  /// app so any device can decrypt a config file without prompting. It
  /// protects the keys from casual file inspection only (obfuscation grade).
  static const String appKeyMaterial = 'langrage.config-transfer.api-keys.v1';

  final AesGcm _algorithm = AesGcm.with256bits();
  final Random _random = Random.secure();

  /// PBKDF2 iterations used for the next envelope.
  ///
  /// Production code keeps the default. Tests may subclass this getter to use
  /// a smaller count while still verifying that metadata matches the count
  /// actually used.
  int get iterations => TransferEncryptedApiKeys.defaultIterations;

  Future<TransferEncryptedApiKeys> encrypt(
    TransferApiKeys keys, {
    required String password,
  }) async {
    final normalizedPassword = password.trim();
    if (normalizedPassword.isEmpty) {
      throw const ConfigTransferCipherException(
        ConfigTransferCipherException.encryptionFailedCode,
        'A non-empty password is required to encrypt API keys.',
      );
    }

    final iterationCount = iterations;
    if (iterationCount <= 0) {
      throw const ConfigTransferCipherException(
        ConfigTransferCipherException.encryptionFailedCode,
        'PBKDF2 iterations must be positive.',
      );
    }

    try {
      final salt = _randomBytes(saltLength);
      final nonce = _randomBytes(nonceLength);
      final secretKey = await _deriveKey(
        normalizedPassword,
        salt,
        iterationCount,
      );
      final clearText = utf8.encode(jsonEncode(keys.toJson()));
      final box = await _algorithm.encrypt(
        clearText,
        secretKey: secretKey,
        nonce: nonce,
      );
      final cipherText = _joinCipherTextAndMac(box);

      return TransferEncryptedApiKeys(
        algorithm: TransferEncryptedApiKeys.algorithmAes256Gcm,
        kdf: TransferEncryptedApiKeys.kdfPbkdf2HmacSha256,
        iterations: iterationCount,
        salt: base64Encode(salt),
        nonce: base64Encode(nonce),
        ciphertext: base64Encode(cipherText),
      );
    } on ConfigTransferCipherException {
      rethrow;
    } catch (_) {
      throw const ConfigTransferCipherException(
        ConfigTransferCipherException.encryptionFailedCode,
        'The API keys could not be encrypted.',
      );
    }
  }

  Future<TransferApiKeys> decrypt(
    TransferEncryptedApiKeys envelope, {
    required String password,
  }) async {
    final normalizedPassword = password.trim();
    if (normalizedPassword.isEmpty) {
      throw const ConfigTransferCipherException(
        ConfigTransferCipherException.decryptionFailedCode,
        'A non-empty password is required to decrypt API keys.',
      );
    }

    final salt = _decodeEnvelopeBytes(
      envelope.salt,
      expectedLength: saltLength,
    );
    final nonce = _decodeEnvelopeBytes(
      envelope.nonce,
      expectedLength: nonceLength,
    );
    final cipherText = _decodeEnvelopeBytes(envelope.ciphertext);
    final macLength = _algorithm.macAlgorithm.macLength;
    if (cipherText.length <= macLength) {
      throw const ConfigTransferCipherException(
        ConfigTransferCipherException.invalidEnvelopeCode,
        'The encrypted API-key ciphertext is malformed.',
      );
    }
    if (envelope.algorithm != TransferEncryptedApiKeys.algorithmAes256Gcm ||
        envelope.kdf != TransferEncryptedApiKeys.kdfPbkdf2HmacSha256 ||
        envelope.iterations <= 0 ||
        envelope.iterations > TransferEncryptedApiKeys.maxSupportedIterations) {
      throw const ConfigTransferCipherException(
        ConfigTransferCipherException.invalidEnvelopeCode,
        'The encrypted API-key envelope metadata is invalid.',
      );
    }

    final splitAt = cipherText.length - macLength;
    final box = SecretBox(
      cipherText.sublist(0, splitAt),
      nonce: nonce,
      mac: Mac(cipherText.sublist(splitAt)),
    );

    try {
      final secretKey = await _deriveKey(
        normalizedPassword,
        salt,
        envelope.iterations,
      );
      final clearText = await _algorithm.decrypt(box, secretKey: secretKey);
      final decoded = jsonDecode(utf8.decode(clearText));
      if (decoded is! Map) {
        throw const FormatException('Decrypted API keys must be an object.');
      }
      final object = <String, Object?>{};
      for (final entry in decoded.entries) {
        if (entry.key is! String) {
          throw const FormatException('API-key field names must be strings.');
        }
        object[entry.key as String] = entry.value;
      }
      return TransferApiKeys.fromJson(object);
    } catch (_) {
      throw const ConfigTransferCipherException(
        ConfigTransferCipherException.decryptionFailedCode,
        'The API keys could not be decrypted.',
      );
    }
  }

  /// Encrypts [keys] with the built-in application key (no user input).
  Future<TransferEncryptedApiKeys> encryptWithAppKey(TransferApiKeys keys) {
    return encrypt(keys, password: appKeyMaterial);
  }

  /// Decrypts an envelope that was produced by [encryptWithAppKey].
  Future<TransferApiKeys> decryptWithAppKey(TransferEncryptedApiKeys envelope) {
    return decrypt(envelope, password: appKeyMaterial);
  }

  Future<SecretKey> _deriveKey(
    String password,
    List<int> salt,
    int iterationCount,
  ) {
    final pbkdf2 = Pbkdf2(
      macAlgorithm: Hmac.sha256(),
      iterations: iterationCount,
      bits: 256,
    );
    return pbkdf2.deriveKeyFromPassword(password: password, nonce: salt);
  }

  Uint8List _randomBytes(int length) {
    final bytes = Uint8List(length);
    for (var index = 0; index < bytes.length; index++) {
      bytes[index] = _random.nextInt(256);
    }
    return bytes;
  }

  Uint8List _joinCipherTextAndMac(SecretBox box) {
    final mac = box.mac.bytes;
    final result = Uint8List(box.cipherText.length + mac.length);
    result.setRange(0, box.cipherText.length, box.cipherText);
    result.setRange(box.cipherText.length, result.length, mac);
    return result;
  }

  List<int> _decodeEnvelopeBytes(String encoded, {int? expectedLength}) {
    try {
      final bytes = base64Decode(encoded);
      if (expectedLength != null && bytes.length != expectedLength) {
        throw const FormatException('Unexpected envelope field length.');
      }
      return bytes;
    } on FormatException {
      throw const ConfigTransferCipherException(
        ConfigTransferCipherException.invalidEnvelopeCode,
        'The encrypted API-key envelope contains malformed data.',
      );
    }
  }
}

/// Stable failure codes for config-transfer API-key encryption.
class ConfigTransferCipherException implements Exception {
  const ConfigTransferCipherException(this.code, this.message);

  static const String encryptionFailedCode = 'encryptionFailed';
  static const String decryptionFailedCode = 'decryptionFailed';
  static const String invalidEnvelopeCode = 'invalidEnvelope';

  final String code;
  final String message;

  @override
  String toString() => 'ConfigTransferCipherException[$code]: $message';
}
