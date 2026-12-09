import 'dart:typed_data';

import '../../../core/ai/cloud_engine_config.dart';
import 'conversation_role.dart';
import 'space_id.dart';
import 'structured_chat.dart';
import 'tts_provider.dart';

enum VoiceSourceKind { presetCopy, design, clone }

enum FishVoiceNameSource { legacyPlaceholder, userSelected }

enum VoiceSelectionKind { preset, custom }

enum LocalChatMode { general, structured }

enum LocalMessageStatus { streaming, complete, failed, interrupted }

enum LocalAudioStatus { pending, synthesizing, ready, failed, missing }

enum LocalMessageInputMode { text, voice }

enum LocalAudioKind { tts, recording }

/// MiMo V2.5 TTS exposes speech pace through natural-language style control,
/// not a numeric request field. These values are therefore stored as style and
/// composed into the `user` message.
enum VoicePace {
  natural('自然', ''),
  slow('稍慢', '以稍慢的语速'),
  verySlow('缓慢', '以缓慢的语速'),
  fast('稍快', '以稍快的语速'),
  veryFast('快速', '以快速的语速');

  const VoicePace(this.label, this.instruction);

  final String label;
  final String instruction;

  static VoicePace? tryParse(Object? value) {
    if (value is! String) {
      return null;
    }
    for (final pace in values) {
      if (pace.name == value) {
        return pace;
      }
    }
    return null;
  }

  static VoicePace fromJson(Object? value) => tryParse(value) ?? natural;
}

class VoiceStyle {
  const VoiceStyle({
    this.playbackRate = 1.0,
    this.pace = VoicePace.natural,
    this.emotion = '',
    this.accent = '',
    this.role = '',
    this.customInstruction = '',
  });

  factory VoiceStyle.fromJson(Map<String, dynamic> json) {
    return VoiceStyle(
      playbackRate: (json['playbackRate'] as num?)?.toDouble() ?? 1.0,
      pace: VoicePace.fromJson(json['pace']),
      emotion: json['emotion'] as String? ?? '',
      accent: json['accent'] as String? ?? '',
      role: json['role'] as String? ?? '',
      customInstruction: json['customInstruction'] as String? ?? '',
    );
  }

  /// Local playback speed only. MiMo does not receive this as a numeric field.
  final double playbackRate;
  final VoicePace pace;
  final String emotion;
  final String accent;
  final String role;
  final String customInstruction;

  bool get hasCustomization =>
      pace != VoicePace.natural ||
      emotion.trim().isNotEmpty ||
      accent.trim().isNotEmpty ||
      role.trim().isNotEmpty ||
      customInstruction.trim().isNotEmpty;

  /// One fluent natural-language sentence for MiMo's `user` message.
  ///
  /// MiMo's documented style control works on prose instructions ("用轻快上扬
  /// 的语调…"), so these fields are composed into one sentence rather than a
  /// key-value list.
  String get instruction {
    final styleParts = <String>[
      if (emotion.trim().isNotEmpty) '用“${emotion.trim()}”的语气',
      if (pace != VoicePace.natural) pace.instruction,
      if (accent.trim().isNotEmpty) '使用“${accent.trim()}”的口音和表达方式',
      if (role.trim().isNotEmpty) '扮演“${role.trim()}”',
    ];
    final head = styleParts.isEmpty
        ? '请自然、清晰地朗读'
        : '请${styleParts.join('，')}，自然、清晰地朗读';
    final custom = customInstruction.trim();
    return custom.isEmpty ? '$head。' : '$head。$custom';
  }

  Map<String, dynamic> toJson() => {
    'playbackRate': playbackRate,
    'pace': pace.name,
    'emotion': emotion,
    'accent': accent,
    'role': role,
    'customInstruction': customInstruction,
  };

  VoiceStyle copyWith({
    double? playbackRate,
    VoicePace? pace,
    String? emotion,
    String? accent,
    String? role,
    String? customInstruction,
  }) {
    return VoiceStyle(
      playbackRate: playbackRate ?? this.playbackRate,
      pace: pace ?? this.pace,
      emotion: emotion ?? this.emotion,
      accent: accent ?? this.accent,
      role: role ?? this.role,
      customInstruction: customInstruction ?? this.customInstruction,
    );
  }
}

class VoiceSnapshot {
  const VoiceSnapshot({
    required this.profileName,
    required this.sourceKind,
    this.presetVoiceId,
    this.designPrompt,
    this.sampleAssetId,
    this.sampleSha256,
    this.style = const VoiceStyle(),
    this.instructionVersion = 1,
    this.fishVoiceNameSource,
  });

  /// Database compatibility only. Fish runtime uses [TtsExecutionContext]
  /// and must not send this placeholder as a MiMo voice identifier.
  factory VoiceSnapshot.fishAudioCompatibility(
    String referenceId, {
    String profileName = 'Fish Audio',
    FishVoiceNameSource fishVoiceNameSource =
        FishVoiceNameSource.legacyPlaceholder,
  }) {
    final normalizedReferenceId = referenceId.trim();
    return VoiceSnapshot(
      profileName: profileName,
      sourceKind: VoiceSourceKind.presetCopy,
      presetVoiceId: normalizedReferenceId,
      fishVoiceNameSource: fishVoiceNameSource,
    );
  }

  factory VoiceSnapshot.forTest({
    VoiceSourceKind sourceKind = VoiceSourceKind.presetCopy,
    String profileName = '测试音色',
    String? presetVoiceId,
    String? designPrompt,
    String? sampleAssetId,
    String? sampleSha256,
    VoiceStyle style = const VoiceStyle(),
    int instructionVersion = 1,
    FishVoiceNameSource? fishVoiceNameSource,
  }) {
    return VoiceSnapshot(
      profileName: profileName,
      sourceKind: sourceKind,
      presetVoiceId:
          presetVoiceId ??
          (sourceKind == VoiceSourceKind.presetCopy ? 'mimo_default' : null),
      designPrompt:
          designPrompt ??
          (sourceKind == VoiceSourceKind.design ? '清晰自然的测试音色' : null),
      sampleAssetId:
          sampleAssetId ??
          (sourceKind == VoiceSourceKind.clone ? 'test-sample' : null),
      sampleSha256:
          sampleSha256 ??
          (sourceKind == VoiceSourceKind.clone ? 'test-sha256' : null),
      style: style,
      instructionVersion: instructionVersion,
      fishVoiceNameSource: fishVoiceNameSource,
    );
  }

  factory VoiceSnapshot.fromJson(Map<String, dynamic> json) {
    final sourceKindValue = json['sourceKind'];
    if (sourceKindValue is! String) {
      throw const FormatException('voice snapshot sourceKind is missing');
    }

    return VoiceSnapshot(
      profileName: json['profileName'] as String? ?? '',
      sourceKind: VoiceSourceKind.values.byName(sourceKindValue),
      presetVoiceId: json['presetVoiceId'] as String?,
      designPrompt: json['designPrompt'] as String?,
      sampleAssetId: json['sampleAssetId'] as String?,
      sampleSha256: json['sampleSha256'] as String?,
      style: json['style'] is Map<String, dynamic>
          ? VoiceStyle.fromJson(json['style'] as Map<String, dynamic>)
          : const VoiceStyle(),
      instructionVersion: (json['instructionVersion'] as num?)?.toInt() ?? 1,
      fishVoiceNameSource: switch (json['fishVoiceNameSource']) {
        'legacyPlaceholder' => FishVoiceNameSource.legacyPlaceholder,
        'userSelected' => FishVoiceNameSource.userSelected,
        _ => null,
      },
    );
  }

  final String profileName;
  final VoiceSourceKind sourceKind;
  final String? presetVoiceId;
  final String? designPrompt;
  final String? sampleAssetId;
  final String? sampleSha256;
  final VoiceStyle style;
  final int instructionVersion;
  final FishVoiceNameSource? fishVoiceNameSource;

  Map<String, dynamic> toJson() => {
    'profileName': profileName,
    'sourceKind': sourceKind.name,
    'presetVoiceId': presetVoiceId,
    'designPrompt': designPrompt,
    'sampleAssetId': sampleAssetId,
    'sampleSha256': sampleSha256,
    'style': style.toJson(),
    'instructionVersion': instructionVersion,
    if (fishVoiceNameSource != null)
      'fishVoiceNameSource': fishVoiceNameSource!.name,
  };
}

class VoiceProfile {
  const VoiceProfile({
    required this.id,
    required this.spaceId,
    required this.name,
    required this.sourceKind,
    this.presetVoiceId,
    this.designPrompt,
    this.sampleAssetId,
    required this.style,
    required this.createdAt,
    required this.updatedAt,
  });

  final String id;
  final SpaceId spaceId;
  final String name;
  final VoiceSourceKind sourceKind;
  final String? presetVoiceId;
  final String? designPrompt;
  final String? sampleAssetId;
  final VoiceStyle style;
  final DateTime createdAt;
  final DateTime updatedAt;
}

class VoiceAsset {
  const VoiceAsset({
    required this.id,
    required this.spaceId,
    required this.relativePath,
    required this.mimeType,
    required this.sha256,
    required this.byteSize,
    required this.createdAt,
  });

  final String id;
  final SpaceId spaceId;
  final String relativePath;
  final String mimeType;
  final String sha256;
  final int byteSize;
  final DateTime createdAt;
}

class VoiceConfigItem {
  VoiceConfigItem({
    required this.clientId,
    required this.name,
    required this.source,
    this.presetVoiceId,
    this.designPrompt,
    required this.style,
    this.sampleBytes,
    this.sampleMimeType,
    this.sampleFileName,
  });

  final String clientId;
  final String name;
  final VoiceSourceKind source;
  final String? presetVoiceId;
  final String? designPrompt;
  final VoiceStyle style;
  final Uint8List? sampleBytes;
  final String? sampleMimeType;
  final String? sampleFileName;
}

class VoiceConfigFile {
  const VoiceConfigFile({
    required this.voices,
    required this.presetOverrides,
    required this.enabled,
    this.exportedAt,
  });

  final List<VoiceConfigItem> voices;
  final List<VoicePresetOverride> presetOverrides;
  final VoiceEnabledTarget enabled;
  final DateTime? exportedAt;
}

class VoiceEnabledTarget {
  const VoiceEnabledTarget({
    required this.kind,
    this.profileClientId,
    this.presetVoiceId,
  });

  final VoiceSelectionKind kind;
  final String? profileClientId;
  final String? presetVoiceId;
}

class VoicePresetOverride {
  const VoicePresetOverride({required this.presetVoiceId, required this.style});

  final String presetVoiceId;
  final VoiceStyle style;
}

class VoiceConfigParseResult {
  const VoiceConfigParseResult({required this.items, required this.skipped});

  final List<VoiceConfigItem> items;
  final List<SkippedVoiceItem> skipped;
}

class SkippedVoiceItem {
  const SkippedVoiceItem({
    required this.index,
    required this.reasonCode,
    required this.message,
    this.name,
  });

  final int index;
  final String? name;
  final String reasonCode;
  final String message;
}

class VoiceImportConflict {
  const VoiceImportConflict({required this.item, required this.existing});

  final VoiceConfigItem item;
  final VoiceProfile existing;
}

class VoiceImportPreview {
  const VoiceImportPreview({
    required this.readyItems,
    required this.conflicts,
    required this.skipped,
    required this.sourceCount,
    this.sourceFileName,
  });

  final List<VoiceConfigItem> readyItems;
  final List<VoiceImportConflict> conflicts;
  final List<SkippedVoiceItem> skipped;
  final int sourceCount;
  final String? sourceFileName;
}

enum VoiceConflictChoice { keepBoth, replace, keepLocal, skip }

class VoiceImportResult {
  const VoiceImportResult({
    required this.imported,
    required this.replaced,
    required this.renamed,
    required this.skipped,
    required this.warnings,
  });

  final int imported;
  final int replaced;
  final int renamed;
  final int skipped;
  final List<String> warnings;
}

class VoiceConfigException implements Exception {
  const VoiceConfigException(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => 'VoiceConfigException($code): $message';
}

class LocalSession {
  const LocalSession({
    required this.id,
    required this.spaceId,
    required this.title,
    required this.mode,
    this.languageCode,
    this.languageName,
    this.level,
    this.topic,
    this.roleSnapshot,
    required this.voiceSnapshot,
    this.ttsContext = const TtsExecutionContext.mimo(),
    this.llmSnapshot,
    this.snapshotVoiceAssetId,
    required this.autoPlay,
    required this.status,
    required this.createdAt,
    required this.updatedAt,
    this.conversationNumber,
    this.scene,
    this.sceneConfirmedAt,
    this.sceneOpeningMessageId,
  });

  final String id;
  final SpaceId spaceId;
  final String title;
  final LocalChatMode mode;
  final String? languageCode;
  final String? languageName;
  final String? level;
  final String? topic;
  final ConversationRoleSnapshot? roleSnapshot;
  final VoiceSnapshot voiceSnapshot;
  final TtsExecutionContext ttsContext;
  final CloudEngineSnapshot? llmSnapshot;
  final String? snapshotVoiceAssetId;
  final bool autoPlay;
  final String status;
  final DateTime createdAt;
  final DateTime updatedAt;
  final int? conversationNumber;
  final StructuredChatScene? scene;
  final DateTime? sceneConfirmedAt;
  final String? sceneOpeningMessageId;
}

class LocalContextSummary {
  const LocalContextSummary({
    required this.spaceId,
    required this.sessionId,
    required this.throughSeq,
    required this.summary,
    required this.updatedAt,
  });

  final SpaceId spaceId;
  final String sessionId;
  final int throughSeq;
  final String summary;
  final DateTime updatedAt;
}

class LocalContextSummaryFingerprint {
  const LocalContextSummaryFingerprint({
    required this.maxSeq,
    required this.messageCount,
    required this.lastUpdatedAtMicros,
  });

  final int maxSeq;
  final int messageCount;
  final int lastUpdatedAtMicros;

  @override
  bool operator ==(Object other) =>
      other is LocalContextSummaryFingerprint &&
      other.maxSeq == maxSeq &&
      other.messageCount == messageCount &&
      other.lastUpdatedAtMicros == lastUpdatedAtMicros;

  @override
  int get hashCode => Object.hash(maxSeq, messageCount, lastUpdatedAtMicros);
}

/// Bounded source data used to update a rolling context summary.
class LocalContextSummarySource {
  const LocalContextSummarySource({
    required this.pendingCount,
    required this.pendingCharacters,
    required this.candidates,
    required this.pendingWindow,
    required this.fingerprint,
  });

  final int pendingCount;
  final int pendingCharacters;
  final List<LocalMessage> candidates;
  final List<LocalMessage> pendingWindow;
  final LocalContextSummaryFingerprint fingerprint;
}

class LocalMessage {
  const LocalMessage({
    required this.id,
    required this.sessionId,
    required this.spaceId,
    required this.seq,
    required this.role,
    required this.text,
    required this.status,
    this.errorCode,
    this.errorMessage,
    required this.createdAt,
    required this.updatedAt,
    this.inputMode = LocalMessageInputMode.text,
    this.voiceDurationMs,
    this.translation,
  });

  final String id;
  final String sessionId;
  final SpaceId spaceId;
  final int seq;
  final String role;
  final String text;
  final LocalMessageStatus status;
  final String? errorCode;
  final String? errorMessage;
  final DateTime createdAt;
  final DateTime updatedAt;
  final LocalMessageInputMode inputMode;
  final int? voiceDurationMs;

  /// Persisted Simplified-Chinese translation of [text], set on demand.
  final String? translation;
}

class LocalAudioSegment {
  const LocalAudioSegment({
    required this.id,
    required this.sessionId,
    required this.messageId,
    required this.spaceId,
    required this.seq,
    required this.text,
    required this.status,
    this.relativePath,
    this.mimeType,
    this.errorCode,
    this.errorMessage,
    required this.createdAt,
    required this.updatedAt,
    this.kind = LocalAudioKind.tts,
  });

  final String id;
  final String sessionId;
  final String messageId;
  final SpaceId spaceId;
  final int seq;
  final String text;
  final LocalAudioStatus status;
  final String? relativePath;
  final String? mimeType;
  final String? errorCode;
  final String? errorMessage;
  final DateTime createdAt;
  final DateTime updatedAt;
  final LocalAudioKind kind;
}

class LocalSessionDeletion {
  const LocalSessionDeletion({
    required this.sessionId,
    this.orphanedSampleAssetId,
  });

  final String sessionId;
  final String? orphanedSampleAssetId;
}

class LocalRecoveryReport {
  const LocalRecoveryReport({
    required this.interruptedMessages,
    required this.missingAudioSegments,
    required this.removedOrphanFiles,
  });

  final int interruptedMessages;
  final int missingAudioSegments;
  final int removedOrphanFiles;
}
