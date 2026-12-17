import '../../features/local_ai/domain/space_id.dart';
import '../../features/local_ai/domain/fish_asr_model.dart';

/// The three independently switchable cloud modalities.
enum AiModality {
  asr,
  llm,
  tts;

  static AiModality fromWire(Object? value) {
    if (value is String) {
      for (final modality in values) {
        if (modality.name == value) {
          return modality;
        }
      }
    }
    throw ArgumentError.value(value, 'value', 'unknown ai modality');
  }
}

enum CloudAdapterType {
  mimoAsr('mimo_asr', AiModality.asr),
  fishAsr('fish_asr', AiModality.asr),
  openAiTranscription('openai_transcription', AiModality.asr),
  openAiChatCompletions('openai_chat_completions', AiModality.llm),
  openAiResponses('openai_responses', AiModality.llm),
  anthropicMessages('anthropic_messages', AiModality.llm),
  mimoTts('mimo_tts', AiModality.tts),
  fishTts('fish_tts', AiModality.tts);

  const CloudAdapterType(this.wire, this.modality);

  final String wire;
  final AiModality modality;

  static CloudAdapterType fromWire(Object? value) {
    if (value is String) {
      for (final adapter in values) {
        if (adapter.wire == value) {
          return adapter;
        }
      }
    }
    throw ArgumentError.value(value, 'value', 'unknown cloud adapter');
  }
}

class CloudConfigRef {
  const CloudConfigRef({
    required this.space,
    required this.modality,
    required this.id,
  });

  final SpaceId space;
  final AiModality modality;
  final String id;

  CloudConfigRef copyWith({SpaceId? space, AiModality? modality, String? id}) {
    return CloudConfigRef(
      space: space ?? this.space,
      modality: modality ?? this.modality,
      id: id ?? this.id,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'space': space.value,
    'modality': modality.name,
    'id': id,
  };

  factory CloudConfigRef.fromJson(Map<String, Object?> json) {
    final space = json['space'];
    final id = json['id'];
    if (space is! String || id is! String || id.trim().isEmpty) {
      throw const FormatException('Invalid cloud config reference.');
    }
    return CloudConfigRef(
      space: SpaceId.parse(space),
      modality: AiModality.fromWire(json['modality']),
      id: id,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CloudConfigRef &&
          other.space == space &&
          other.modality == modality &&
          other.id == id;

  @override
  int get hashCode => Object.hash(space, modality, id);

  @override
  String toString() => '${space.value}/${modality.name}/$id';
}

class CloudEndpoint {
  const CloudEndpoint({required this.baseUrl, required this.path});

  final String baseUrl;
  final String path;

  Uri get uri {
    final normalizedBase = baseUrl.trim().replaceFirst(RegExp(r'/+$'), '');
    final normalizedPath = path.trim().replaceFirst(RegExp(r'^/+'), '');
    if (normalizedBase.isEmpty) {
      throw const FormatException('Cloud endpoint base URL must not be empty.');
    }
    if (normalizedPath.isEmpty) {
      return Uri.parse(normalizedBase);
    }
    return Uri.parse('$normalizedBase/$normalizedPath');
  }

  /// Stable identity for consent, cache and stray-key protection.

  String get normalizedKey {
    final value = uri;
    final scheme = value.scheme.toLowerCase();
    final host = value.host.toLowerCase();
    final port = value.hasPort ? ':${value.port}' : '';
    final normalizedPath = value.path.replaceFirst(RegExp(r'/+$'), '');
    final query = value.hasQuery ? '?${value.query}' : '';
    return '$scheme://$host$port$normalizedPath$query';
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'baseUrl': baseUrl,
    'path': path,
  };

  factory CloudEndpoint.fromJson(Map<String, Object?> json) {
    final baseUrl = json['baseUrl'];
    final path = json['path'];
    if (baseUrl is! String || path is! String) {
      throw const FormatException('Invalid cloud endpoint.');
    }
    return CloudEndpoint(baseUrl: baseUrl, path: path);
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CloudEndpoint && other.normalizedKey == normalizedKey;

  @override
  int get hashCode => normalizedKey.hashCode;
}

enum CloudAuthMode {
  none,
  header;

  static CloudAuthMode fromWire(Object? value) {
    if (value is String) {
      for (final mode in values) {
        if (mode.name == value) {
          return mode;
        }
      }
    }
    throw ArgumentError.value(value, 'value', 'unknown auth mode');
  }
}

class CloudAuthConfig {
  const CloudAuthConfig.none()
    : mode = CloudAuthMode.none,
      headerName = null,
      valueTemplate = null;

  const CloudAuthConfig.header({
    required this.headerName,
    required this.valueTemplate,
  }) : mode = CloudAuthMode.header;

  final CloudAuthMode mode;
  final String? headerName;
  final String? valueTemplate;

  bool get requiresCredential =>
      mode == CloudAuthMode.header &&
      (valueTemplate?.contains('{{apiKey}}') ?? false);

  Map<String, String> buildHeaders(String? apiKey) {
    if (mode == CloudAuthMode.none) {
      return const <String, String>{};
    }
    final name = headerName?.trim() ?? '';
    final template = valueTemplate;
    if (name.isEmpty || template == null) {
      throw const FormatException('Invalid cloud authentication config.');
    }
    final trimmedKey = apiKey?.trim();
    if (template.contains('{{apiKey}}') &&
        (trimmedKey == null || trimmedKey.isEmpty)) {
      throw const FormatException('Cloud credential is missing.');
    }
    final value = template.replaceAll('{{apiKey}}', trimmedKey ?? '');
    for (final rune in value.runes) {
      if (rune != 0x09 && (rune < 0x20 || rune > 0x7e)) {
        throw const FormatException('Invalid cloud authentication value.');
      }
    }
    return Map<String, String>.unmodifiable(<String, String>{name: value});
  }

  String get normalizedKey {
    if (mode == CloudAuthMode.none) {
      return 'none';
    }
    return 'header:${headerName?.trim().toLowerCase()}:${valueTemplate?.trim()}';
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'mode': mode.name,
    if (headerName != null) 'headerName': headerName,
    if (valueTemplate != null) 'valueTemplate': valueTemplate,
  };

  factory CloudAuthConfig.fromJson(Map<String, Object?> json) {
    final mode = CloudAuthMode.fromWire(json['mode']);
    if (mode == CloudAuthMode.none) {
      return const CloudAuthConfig.none();
    }
    final headerName = json['headerName'];
    final valueTemplate = json['valueTemplate'];
    if (headerName is! String ||
        headerName.trim().isEmpty ||
        valueTemplate is! String) {
      throw const FormatException('Invalid cloud authentication config.');
    }
    return CloudAuthConfig.header(
      headerName: headerName,
      valueTemplate: valueTemplate,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CloudAuthConfig && other.normalizedKey == normalizedKey;

  @override
  int get hashCode => normalizedKey.hashCode;
}

class CloudProviderConfig {
  const CloudProviderConfig({
    required this.ref,
    required this.adapterType,
    required this.displayName,
    required this.endpoint,
    required this.modelName,
    required this.auth,
    this.extraParams = const <String, Object?>{},
    this.isArchived = false,
    this.isReady = true,
    this.createdAt,
    this.updatedAt,
  });

  final CloudConfigRef ref;
  final CloudAdapterType adapterType;
  final String displayName;
  final CloudEndpoint endpoint;
  final String modelName;
  final CloudAuthConfig auth;
  final Map<String, Object?> extraParams;
  final bool isArchived;
  final bool isReady;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  String get id => ref.id;
  SpaceId get space => ref.space;
  AiModality get modality => ref.modality;

  /// Everything a credential may be scoped to. Display names and model ids
  /// are intentionally excluded so changing only those can reuse a key.
  String get credentialTargetIdentity =>
      '${endpoint.normalizedKey}|${auth.normalizedKey}';

  CloudProviderConfig copyWith({
    CloudConfigRef? ref,
    CloudAdapterType? adapterType,
    String? displayName,
    CloudEndpoint? endpoint,
    String? modelName,
    CloudAuthConfig? auth,
    Map<String, Object?>? extraParams,
    bool? isArchived,
    bool? isReady,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) {
    return CloudProviderConfig(
      ref: ref ?? this.ref,
      adapterType: adapterType ?? this.adapterType,
      displayName: displayName ?? this.displayName,
      endpoint: endpoint ?? this.endpoint,
      modelName: modelName ?? this.modelName,
      auth: auth ?? this.auth,
      extraParams: extraParams ?? this.extraParams,
      isArchived: isArchived ?? this.isArchived,
      isReady: isReady ?? this.isReady,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }
}

class CloudEngineSnapshot {
  const CloudEngineSnapshot({
    required this.ref,
    required this.adapterType,
    required this.displayName,
    required this.endpoint,
    required this.modelName,
    required this.auth,
    this.extraParams = const <String, Object?>{},
  });

  factory CloudEngineSnapshot.fromConfig(CloudProviderConfig config) {
    return CloudEngineSnapshot(
      ref: config.ref,
      adapterType: config.adapterType,
      displayName: config.displayName,
      endpoint: config.endpoint,
      modelName: config.modelName,
      auth: config.auth,
      extraParams: _deepCopyMap(config.extraParams),
    );
  }

  final CloudConfigRef ref;
  final CloudAdapterType adapterType;
  final String displayName;
  final CloudEndpoint endpoint;
  final String modelName;
  final CloudAuthConfig auth;
  final Map<String, Object?> extraParams;

  AiModality get modality => ref.modality;
  String get credentialTargetIdentity =>
      '${endpoint.normalizedKey}|${auth.normalizedKey}';

  Map<String, Object?> toJson() => <String, Object?>{
    'ref': ref.toJson(),
    'adapterType': adapterType.wire,
    'displayName': displayName,
    'endpoint': endpoint.toJson(),
    'modelName': modelName,
    'auth': auth.toJson(),
    'extraParams': _deepCopyMap(extraParams),
  };

  factory CloudEngineSnapshot.fromJson(Map<String, Object?> json) {
    final ref = _requiredMap(json['ref'], 'ref');
    final endpoint = _requiredMap(json['endpoint'], 'endpoint');
    final auth = _requiredMap(json['auth'], 'auth');
    final extra = _optionalMap(json['extraParams'], 'extraParams');
    final displayName = json['displayName'];
    final modelName = json['modelName'];
    if (displayName is! String || modelName is! String) {
      throw const FormatException('Invalid cloud engine snapshot.');
    }
    return CloudEngineSnapshot(
      ref: CloudConfigRef.fromJson(ref),
      adapterType: CloudAdapterType.fromWire(json['adapterType']),
      displayName: displayName,
      endpoint: CloudEndpoint.fromJson(endpoint),
      modelName: modelName,
      auth: CloudAuthConfig.fromJson(auth),
      extraParams: _deepCopyMap(extra),
    );
  }
}

abstract final class CloudBuiltInConfigs {
  static const String mimoAsrId = 'builtin-mimo-asr';
  static const String fishAsrId = 'builtin-fish-asr';
  static const String mimoTtsId = 'builtin-mimo-tts';
  static const String fishTtsId = 'builtin-fish-tts';
  static const String mimoLlmId = 'builtin-mimo-llm';
  static const List<CloudAdapterType> userSelectableAsrAdapters =
      <CloudAdapterType>[CloudAdapterType.mimoAsr, CloudAdapterType.fishAsr];
  static const List<CloudAdapterType> userSelectableTtsAdapters =
      <CloudAdapterType>[CloudAdapterType.mimoTts, CloudAdapterType.fishTts];

  static const CloudEndpoint mimoEndpoint = CloudEndpoint(
    baseUrl: 'https://api.xiaomimimo.com/v1',
    path: 'chat/completions',
  );
  static const CloudEndpoint fishEndpoint = CloudEndpoint(
    baseUrl: 'https://api.fish.audio',
    path: 'v1/tts',
  );
  static const CloudEndpoint fishAsrEndpoint = CloudEndpoint(
    baseUrl: 'https://api.fish.audio',
    path: 'v1/asr',
  );
  static const CloudAuthConfig mimoAuth = CloudAuthConfig.header(
    headerName: 'Authorization',
    valueTemplate: 'Bearer {{apiKey}}',
  );
  static const CloudAuthConfig fishAuth = CloudAuthConfig.header(
    headerName: 'Authorization',
    valueTemplate: 'Bearer {{apiKey}}',
  );

  static CloudProviderConfig mimoAsr(SpaceId space) => CloudProviderConfig(
    ref: CloudConfigRef(space: space, modality: AiModality.asr, id: mimoAsrId),
    adapterType: CloudAdapterType.mimoAsr,
    displayName: 'MiMo 语音识别',
    endpoint: mimoEndpoint,
    modelName: 'mimo-v2.5-asr',
    auth: mimoAuth,
  );

  static CloudProviderConfig fishAsr(
    SpaceId space, {
    FishAsrModel model = FishAsrModel.transcribe2Pro,
  }) => CloudProviderConfig(
    ref: CloudConfigRef(space: space, modality: AiModality.asr, id: fishAsrId),
    adapterType: CloudAdapterType.fishAsr,
    displayName: 'Fish Audio 语音识别',
    endpoint: fishAsrEndpoint,
    modelName: model.wire,
    auth: fishAuth,
  );

  static CloudProviderConfig mimoTts(SpaceId space) => CloudProviderConfig(
    ref: CloudConfigRef(space: space, modality: AiModality.tts, id: mimoTtsId),
    adapterType: CloudAdapterType.mimoTts,
    displayName: 'MiMo 语音合成',
    endpoint: mimoEndpoint,
    modelName: 'mimo-v2.5-tts',
    auth: mimoAuth,
  );

  static CloudProviderConfig fishTts(
    SpaceId space, {
    String modelName = 's3-pro',
  }) => CloudProviderConfig(
    ref: CloudConfigRef(space: space, modality: AiModality.tts, id: fishTtsId),
    adapterType: CloudAdapterType.fishTts,
    displayName: 'Fish Audio',
    endpoint: fishEndpoint,
    modelName: modelName,
    auth: fishAuth,
  );

  /// The voice providers exposed by the product UI.
  ///
  /// Adding a provider to this list is a code change and requires a matching
  /// adapter registered with the cloud engine registry. Persisted voice
  /// profiles alone must never make an unknown provider selectable.
  static List<CloudAdapterType> userSelectableVoiceAdapters(
    AiModality modality,
  ) {
    return switch (modality) {
      AiModality.asr => userSelectableAsrAdapters,
      AiModality.tts => userSelectableTtsAdapters,
      AiModality.llm => const <CloudAdapterType>[],
    };
  }

  static bool isUserSelectableVoiceAdapter(
    AiModality modality,
    CloudAdapterType adapter,
  ) => userSelectableVoiceAdapters(modality).contains(adapter);

  static String voiceProviderId(CloudAdapterType adapter) {
    return switch (adapter) {
      CloudAdapterType.mimoAsr => mimoAsrId,
      CloudAdapterType.fishAsr => fishAsrId,
      CloudAdapterType.mimoTts => mimoTtsId,
      CloudAdapterType.fishTts => fishTtsId,
      _ => throw ArgumentError.value(
        adapter.wire,
        'adapter',
        'is not a product voice provider',
      ),
    };
  }

  static bool isBuiltInVoiceConfig(CloudProviderConfig config) {
    if (!isUserSelectableVoiceAdapter(config.modality, config.adapterType)) {
      return false;
    }
    return config.id == voiceProviderId(config.adapterType);
  }
}

Map<String, Object?> _requiredMap(Object? value, String field) {
  if (value is! Map) {
    throw FormatException('Expected "$field" to be a JSON object.');
  }
  return _deepCopyMap(value.cast<String, Object?>());
}

Map<String, Object?> _optionalMap(Object? value, String field) {
  if (value == null) {
    return const <String, Object?>{};
  }
  if (value is! Map) {
    throw FormatException('Expected "$field" to be a JSON object.');
  }
  return _deepCopyMap(value.cast<String, Object?>());
}

Map<String, Object?> _deepCopyMap(Map<String, Object?> source) {
  return Map<String, Object?>.unmodifiable(<String, Object?>{
    for (final entry in source.entries) entry.key: _deepCopyValue(entry.value),
  });
}

Object? _deepCopyValue(Object? value) {
  if (value is Map) {
    return _deepCopyMap(value.cast<String, Object?>());
  }
  if (value is List) {
    return List<Object?>.unmodifiable(value.map(_deepCopyValue));
  }
  return value;
}
