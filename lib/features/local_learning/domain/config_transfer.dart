/// Conflict handling used when restoring API keys from a snapshot.
enum TransferConflictMode { mergeKeepLocal, mergeUseImport, replaceCategory }

/// AI profile records restored through the repository layer.
class TransferAiSettings {
  const TransferAiSettings({
    this.profiles = const <Map<String, Object?>>[],
    this.activeProfileId,
  });

  final List<Map<String, Object?>> profiles;
  final String? activeProfileId;

  Map<String, Object?> toJson() => <String, Object?>{
    'profiles': profiles,
    'activeProfileId': activeProfileId,
  };
}

/// Language records restored through the repository layer.
class TransferLanguageCatalog {
  const TransferLanguageCatalog({
    this.languages = const <Map<String, Object?>>[],
  });

  final List<Map<String, Object?>> languages;
}

/// API-key storage mode used by the snapshot envelope.
enum TransferApiKeysMode {
  omitted('omitted'),
  plaintext('plaintext'),
  encrypted('encrypted');

  const TransferApiKeysMode(this.wire);

  final String wire;
}

/// Identifies which key protects an encrypted API-key envelope.
enum TransferApiKeyProtection {
  appKey('appKey'),
  password('password');

  const TransferApiKeyProtection(this.wire);

  final String wire;
}

/// Plain API-key bundle used by the cipher.
class TransferApiKeys {
  const TransferApiKeys({
    this.llmProfiles = const <String, String>{},
    this.voiceApiKey,
    this.fishApiKey,
  });

  final Map<String, String> llmProfiles;
  final String? voiceApiKey;
  final String? fishApiKey;

  factory TransferApiKeys.fromJson(Map<String, Object?> json) {
    _rejectUnknownKeys(
      json,
      const <String>{'llmProfiles', 'voiceApiKey', 'fishApiKey'},
      'invalidApiKeys',
      r'$.apiKeys.keys',
    );
    final rawProfiles = json['llmProfiles'];
    final profiles = <String, String>{};
    if (rawProfiles != null) {
      final profileMap = _stringKeyedMap(
        rawProfiles,
        'invalidApiKeys',
        r'$.apiKeys.keys.llmProfiles',
      );
      for (final entry in profileMap.entries) {
        final value = entry.value;
        if (value is! String) {
          throw ConfigTransferFormatException(
            ConfigTransferFormatException.invalidApiKeysCode,
            'LLM API keys must be strings.',
            path: '\$.apiKeys.keys.llmProfiles.${entry.key}',
          );
        }
        profiles[entry.key] = value;
      }
    }

    final voiceApiKey = json['voiceApiKey'];
    if (voiceApiKey != null && voiceApiKey is! String) {
      throw const ConfigTransferFormatException(
        ConfigTransferFormatException.invalidApiKeysCode,
        'voiceApiKey must be a string or null.',
        path: r'$.apiKeys.keys.voiceApiKey',
      );
    }

    final fishApiKey = json['fishApiKey'];
    if (fishApiKey != null && fishApiKey is! String) {
      throw const ConfigTransferFormatException(
        ConfigTransferFormatException.invalidApiKeysCode,
        'fishApiKey must be a string or null.',
        path: r'$.apiKeys.keys.fishApiKey',
      );
    }

    return TransferApiKeys(
      llmProfiles: Map<String, String>.unmodifiable(profiles),
      fishApiKey: fishApiKey as String?,
      voiceApiKey: voiceApiKey as String?,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'llmProfiles': llmProfiles,
    'fishApiKey': fishApiKey,
    'voiceApiKey': voiceApiKey,
  };
}

/// AES-GCM envelope metadata and ciphertext for an encrypted key bundle.
class TransferEncryptedApiKeys {
  const TransferEncryptedApiKeys({
    required this.algorithm,
    required this.kdf,
    required this.iterations,
    required this.salt,
    required this.nonce,
    required this.ciphertext,
    this.protection = TransferApiKeyProtection.appKey,
  });

  static const String algorithmAes256Gcm = 'AES-256-GCM';
  static const String kdfPbkdf2HmacSha256 = 'PBKDF2-HMAC-SHA256';
  static const int defaultIterations = 600000;
  static const int maxSupportedIterations = 1000000;

  final String algorithm;
  final String kdf;
  final int iterations;
  final String salt;
  final String nonce;
  final String ciphertext;
  final TransferApiKeyProtection protection;

  factory TransferEncryptedApiKeys.fromJson(Map<String, Object?> json) {
    _rejectUnknownKeys(
      json,
      const <String>{'mode', 'encryption', 'ciphertext'},
      'invalidApiKeys',
      r'$.apiKeys',
    );
    if (json['mode'] != TransferApiKeysMode.encrypted.wire) {
      throw const ConfigTransferFormatException(
        ConfigTransferFormatException.invalidApiKeysCode,
        'Encrypted API-key metadata requires mode "encrypted".',
        path: r'$.apiKeys.mode',
      );
    }

    final encryptionValue = json['encryption'];
    if (encryptionValue is! Map) {
      throw const ConfigTransferFormatException(
        ConfigTransferFormatException.invalidApiKeysCode,
        'Encrypted API-key metadata requires an encryption object.',
        path: r'$.apiKeys.encryption',
      );
    }
    final encryption = _stringKeyedMap(
      encryptionValue,
      'invalidApiKeys',
      r'$.apiKeys.encryption',
    );
    _rejectUnknownKeys(
      encryption,
      const <String>{
        'algorithm',
        'kdf',
        'iterations',
        'salt',
        'nonce',
        'protection',
      },
      'invalidApiKeys',
      r'$.apiKeys.encryption',
    );

    final algorithm = _requiredString(
      encryption,
      'algorithm',
      'invalidApiKeys',
      r'$.apiKeys.encryption.algorithm',
    );
    final kdf = _requiredString(
      encryption,
      'kdf',
      'invalidApiKeys',
      r'$.apiKeys.encryption.kdf',
    );
    final iterationsValue = encryption['iterations'];
    if (iterationsValue is! int ||
        iterationsValue <= 0 ||
        iterationsValue > maxSupportedIterations) {
      throw const ConfigTransferFormatException(
        ConfigTransferFormatException.invalidApiKeysCode,
        'Encrypted API-key iterations are outside the supported range.',
        path: r'$.apiKeys.encryption.iterations',
      );
    }
    final salt = _requiredString(
      encryption,
      'salt',
      'invalidApiKeys',
      r'$.apiKeys.encryption.salt',
    );
    final nonce = _requiredString(
      encryption,
      'nonce',
      'invalidApiKeys',
      r'$.apiKeys.encryption.nonce',
    );
    final protectionValue = encryption['protection'];
    final protection = switch (protectionValue) {
      null => TransferApiKeyProtection.appKey,
      'appKey' => TransferApiKeyProtection.appKey,
      'password' => TransferApiKeyProtection.password,
      _ => throw const ConfigTransferFormatException(
        ConfigTransferFormatException.invalidApiKeysCode,
        'Unsupported API-key protection.',
        path: r'$.apiKeys.encryption.protection',
      ),
    };
    final ciphertext = _requiredString(
      json,
      'ciphertext',
      'invalidApiKeys',
      r'$.apiKeys.ciphertext',
    );

    if (algorithm != algorithmAes256Gcm) {
      throw const ConfigTransferFormatException(
        ConfigTransferFormatException.invalidApiKeysCode,
        'Encrypted API keys must use AES-256-GCM.',
        path: r'$.apiKeys.encryption.algorithm',
      );
    }
    if (kdf != kdfPbkdf2HmacSha256) {
      throw const ConfigTransferFormatException(
        ConfigTransferFormatException.invalidApiKeysCode,
        'Encrypted API keys must use PBKDF2-HMAC-SHA256.',
        path: r'$.apiKeys.encryption.kdf',
      );
    }

    return TransferEncryptedApiKeys(
      algorithm: algorithm,
      kdf: kdf,
      iterations: iterationsValue,
      salt: salt,
      nonce: nonce,
      ciphertext: ciphertext,
      protection: protection,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'mode': TransferApiKeysMode.encrypted.wire,
    'encryption': <String, Object?>{
      'algorithm': algorithm,
      'kdf': kdf,
      'iterations': iterations,
      'salt': salt,
      'nonce': nonce,
      'protection': protection.wire,
    },
    'ciphertext': ciphertext,
  };
}

/// The encrypted API-key subsection stored in a snapshot envelope.
class TransferApiKeySection {
  const TransferApiKeySection.encrypted(this.encrypted)
    : mode = TransferApiKeysMode.encrypted;

  final TransferApiKeysMode mode;
  final TransferEncryptedApiKeys encrypted;

  factory TransferApiKeySection.fromJson(Map<String, Object?> json) {
    final mode = json['mode'];
    if (mode != TransferApiKeysMode.encrypted.wire) {
      throw const ConfigTransferFormatException(
        ConfigTransferFormatException.invalidApiKeysCode,
        'The snapshot API-key envelope requires mode "encrypted".',
        path: r'$.apiKeys.mode',
      );
    }
    return TransferApiKeySection.encrypted(
      TransferEncryptedApiKeys.fromJson(json),
    );
  }

  Map<String, Object?> toJson() => encrypted.toJson();
}

/// Stable format error codes emitted by the API-key envelope decoder.
class ConfigTransferFormatException implements Exception {
  const ConfigTransferFormatException(this.code, this.message, {this.path});

  static const String invalidFormatCode = 'invalidFormat';
  static const String invalidApiKeysCode = 'invalidApiKeys';

  final String code;
  final String message;
  final String? path;

  @override
  String toString() {
    final location = path == null ? '' : ' ($path)';
    return 'ConfigTransferFormatException[$code]$location: $message';
  }
}

void _rejectUnknownKeys(
  Map<String, Object?> json,
  Set<String> allowed,
  String code,
  String path,
) {
  for (final key in json.keys) {
    if (!allowed.contains(key)) {
      throw ConfigTransferFormatException(
        code,
        'Unknown field "$key".',
        path: '$path.$key',
      );
    }
  }
}

Map<String, Object?> _stringKeyedMap(Object? value, String code, String path) {
  if (value is! Map) {
    throw ConfigTransferFormatException(
      code,
      '$path must be a JSON object.',
      path: path,
    );
  }
  final result = <String, Object?>{};
  for (final entry in value.entries) {
    final key = entry.key;
    if (key is! String) {
      throw ConfigTransferFormatException(
        code,
        '$path contains a non-string key.',
        path: path,
      );
    }
    result[key] = entry.value;
  }
  return result;
}

String _requiredString(
  Map<String, Object?> json,
  String key,
  String code,
  String path,
) {
  final value = json[key];
  if (value is! String || value.isEmpty) {
    throw ConfigTransferFormatException(
      code,
      '$path must be a non-empty string.',
      path: path,
    );
  }
  return value;
}

class ConfigTransferServiceException implements Exception {
  const ConfigTransferServiceException(this.code, this.message);

  static const String invalidFormatCode = 'invalidFormat';
  static const String apiKeyPasswordRequiredCode = 'apiKeyPasswordRequired';
  static const String apiKeyPasswordTooShortCode = 'apiKeyPasswordTooShort';
  static const String apiKeyPasswordInvalidCode = 'apiKeyPasswordInvalid';
  static const String apiKeyStorageFailedCode = 'apiKeyStorageFailed';

  final String code;
  final String message;

  @override
  String toString() => 'ConfigTransferServiceException($code): $message';
}
