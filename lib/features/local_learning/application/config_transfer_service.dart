import 'dart:convert';

import '../../local_ai/data/llm_provider_key_store.dart';
import '../../local_ai/domain/space_id.dart';
import '../domain/config_transfer.dart';
import 'config_transfer_cipher.dart';

/// Handles the encrypted API-key envelope carried by database snapshots.
class ConfigTransferService {
  ConfigTransferService({
    required this._aiSettings,
    ConfigTransferCipher? cipher,
  }) : _cipher = cipher ?? ConfigTransferCipher();

  final AiSettingsTransferStore _aiSettings;
  final ConfigTransferCipher _cipher;

  Future<Set<String>> snapshotApiKeyProfileIds(SpaceId space) =>
      _aiSettings.snapshotProfileIds(space);

  Future<void> clearApiKeysForSnapshot(
    SpaceId space, {
    required Set<String> profileIds,
  }) async {
    try {
      await _aiSettings.clearApiKeys(space, profileIds);
    } on Object {
      throw const ConfigTransferServiceException(
        ConfigTransferServiceException.apiKeyStorageFailedCode,
        'API Key 写入失败。',
      );
    }
  }

  Future<String> encryptApiKeysForSnapshot(
    SpaceId space, {
    required String password,
  }) async {
    final normalized = password.trim();
    if (normalized.isEmpty) {
      throw const ConfigTransferServiceException(
        ConfigTransferServiceException.apiKeyPasswordRequiredCode,
        '请设置 API Key 加密口令。',
      );
    }
    if (normalized.length < 8) {
      throw const ConfigTransferServiceException(
        ConfigTransferServiceException.apiKeyPasswordTooShortCode,
        'API Key 加密口令至少需要 8 个字符。',
      );
    }
    final keys = await _aiSettings.readApiKeys(space);
    final encrypted = await _cipher.encrypt(keys, password: normalized);
    final envelope = TransferEncryptedApiKeys(
      algorithm: encrypted.algorithm,
      kdf: encrypted.kdf,
      iterations: encrypted.iterations,
      salt: encrypted.salt,
      nonce: encrypted.nonce,
      ciphertext: encrypted.ciphertext,
      protection: TransferApiKeyProtection.password,
    );
    return jsonEncode(TransferApiKeySection.encrypted(envelope).toJson());
  }

  Future<TransferApiKeys> decryptApiKeysFromSnapshot(
    String envelopeJson, {
    required String password,
  }) async {
    final normalized = password.trim();
    if (normalized.isEmpty) {
      throw const ConfigTransferServiceException(
        ConfigTransferServiceException.apiKeyPasswordRequiredCode,
        '请输入 API Key 解密口令。',
      );
    }

    final Object? decoded;
    try {
      decoded = jsonDecode(envelopeJson);
    } on FormatException {
      throw const ConfigTransferServiceException(
        ConfigTransferServiceException.invalidFormatCode,
        '快照的密钥信封格式无效。',
      );
    }
    if (decoded is! Map) {
      throw const ConfigTransferServiceException(
        ConfigTransferServiceException.invalidFormatCode,
        '快照的密钥信封格式无效。',
      );
    }
    final section = TransferApiKeySection.fromJson(
      Map<String, Object?>.from(decoded),
    );
    final envelope = section.encrypted;
    if (section.mode != TransferApiKeysMode.encrypted ||
        envelope.protection != TransferApiKeyProtection.password) {
      throw const ConfigTransferServiceException(
        ConfigTransferServiceException.invalidFormatCode,
        '快照的密钥信封格式无效。',
      );
    }

    try {
      return await _cipher.decrypt(envelope, password: normalized);
    } on ConfigTransferCipherException {
      throw const ConfigTransferServiceException(
        ConfigTransferServiceException.apiKeyPasswordInvalidCode,
        'API Key 解密失败，请检查口令或文件是否损坏。',
      );
    }
  }

  Future<void> restoreApiKeysForSnapshot(
    SpaceId space, {
    required TransferApiKeys keys,
    required TransferConflictMode mode,
    AiConfigRestoreResult? configResult,
  }) async {
    try {
      await _aiSettings.restoreApiKeys(
        space: space,
        keys: keys,
        mode: mode,
        configResult: configResult,
      );
    } on Object {
      throw const ConfigTransferServiceException(
        ConfigTransferServiceException.apiKeyStorageFailedCode,
        'API Key 写入失败。',
      );
    }
  }
}
