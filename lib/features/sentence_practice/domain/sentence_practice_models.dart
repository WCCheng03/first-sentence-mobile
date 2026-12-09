import '../../../core/ai/cloud_engine_config.dart';
import 'sentence_practice_errors.dart';

const int sentencePracticeMinQuestionCount = 1;
const int sentencePracticeMaxQuestionCount = 10;
const int sentencePracticeMaxTopicRunes = 60;

/// User-selected practice shape that is remembered across sessions.
class SentencePracticeSettings {
  const SentencePracticeSettings({
    this.exerciseMode = SentencePracticeExerciseMode.sentence,
    this.topic = '',
    this.difficulty = SentencePracticeDifficulty.a1,
    this.questionCount = 5,
  });

  static const defaults = SentencePracticeSettings();

  final SentencePracticeExerciseMode exerciseMode;
  final String topic;
  final SentencePracticeDifficulty difficulty;
  final int questionCount;

  SentencePracticeSettings copyWith({
    SentencePracticeExerciseMode? exerciseMode,
    String? topic,
    SentencePracticeDifficulty? difficulty,
    int? questionCount,
  }) {
    return SentencePracticeSettings(
      exerciseMode: exerciseMode ?? this.exerciseMode,
      topic: topic ?? this.topic,
      difficulty: difficulty ?? this.difficulty,
      questionCount: questionCount ?? this.questionCount,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'exerciseMode': exerciseMode.wireValue,
    'topic': topic,
    'difficulty': difficulty.wireValue,
    'questionCount': questionCount,
  };

  factory SentencePracticeSettings.fromJson(Map<String, Object?> json) {
    final topic = _requiredString(json, 'topic');
    final questionCount = _requiredInt(json, 'questionCount');
    if (topic.runes.length > sentencePracticeMaxTopicRunes ||
        questionCount < sentencePracticeMinQuestionCount ||
        questionCount > sentencePracticeMaxQuestionCount) {
      throw const FormatException('Invalid sentence-practice settings.');
    }
    return SentencePracticeSettings(
      exerciseMode: SentencePracticeExerciseMode.fromWireValue(
        json['exerciseMode'],
      ),
      topic: topic,
      difficulty: SentencePracticeDifficulty.fromWireValue(json['difficulty']),
      questionCount: questionCount,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SentencePracticeSettings &&
          other.exerciseMode == exerciseMode &&
          other.topic == topic &&
          other.difficulty == difficulty &&
          other.questionCount == questionCount;

  @override
  int get hashCode =>
      Object.hash(exerciseMode, topic, difficulty, questionCount);
}

/// Fully resolved, session-start configuration.
class SentencePracticeConfig {
  const SentencePracticeConfig({
    required this.languageCode,
    required this.languageName,
    required this.exerciseMode,
    required this.topic,
    required this.difficulty,
    required this.questionCount,
  });

  final String languageCode;
  final String languageName;
  final SentencePracticeExerciseMode exerciseMode;
  final String topic;
  final SentencePracticeDifficulty difficulty;
  final int questionCount;

  SentencePracticeConfig copyWith({
    String? languageCode,
    String? languageName,
    SentencePracticeExerciseMode? exerciseMode,
    String? topic,
    SentencePracticeDifficulty? difficulty,
    int? questionCount,
  }) {
    return SentencePracticeConfig(
      languageCode: languageCode ?? this.languageCode,
      languageName: languageName ?? this.languageName,
      exerciseMode: exerciseMode ?? this.exerciseMode,
      topic: topic ?? this.topic,
      difficulty: difficulty ?? this.difficulty,
      questionCount: questionCount ?? this.questionCount,
    );
  }

  SentencePracticeSettings get settings => SentencePracticeSettings(
    exerciseMode: exerciseMode,
    topic: topic,
    difficulty: difficulty,
    questionCount: questionCount,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'languageCode': languageCode,
    'languageName': languageName,
    'exerciseMode': exerciseMode.wireValue,
    'topic': topic,
    'difficulty': difficulty.wireValue,
    'questionCount': questionCount,
  };

  factory SentencePracticeConfig.fromJson(Map<String, Object?> json) {
    final config = SentencePracticeConfig(
      languageCode: _requiredString(json, 'languageCode'),
      languageName: _requiredString(json, 'languageName'),
      exerciseMode: SentencePracticeExerciseMode.fromWireValue(
        json['exerciseMode'],
      ),
      topic: _requiredString(json, 'topic'),
      difficulty: SentencePracticeDifficulty.fromWireValue(json['difficulty']),
      questionCount: _requiredInt(json, 'questionCount'),
    );
    validateSentencePracticeConfig(config);
    return config;
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SentencePracticeConfig &&
          other.languageCode == languageCode &&
          other.languageName == languageName &&
          other.exerciseMode == exerciseMode &&
          other.topic == topic &&
          other.difficulty == difficulty &&
          other.questionCount == questionCount;

  @override
  int get hashCode => Object.hash(
    languageCode,
    languageName,
    exerciseMode,
    topic,
    difficulty,
    questionCount,
  );
}

enum SentencePracticeExerciseMode {
  sentence('sentence'),
  translation('translation'),
  mixed('mixed');

  const SentencePracticeExerciseMode(this.wireValue);

  final String wireValue;

  static SentencePracticeExerciseMode fromWireValue(Object? value) {
    return _enumFromWireValue(values, value, (item) => item.wireValue);
  }
}

enum SentencePracticeQuestionType {
  sentence('sentence'),
  translation('translation');

  const SentencePracticeQuestionType(this.wireValue);

  final String wireValue;

  static SentencePracticeQuestionType fromWireValue(Object? value) {
    return _enumFromWireValue(values, value, (item) => item.wireValue);
  }
}

enum SentencePracticeDifficulty {
  a1('A1', 'A1'),
  a2('A2', 'A2'),
  b1('B1', 'B1'),
  b2('B2', 'B2'),
  c1('C1', 'C1');

  const SentencePracticeDifficulty(this.wireValue, this.label);

  final String wireValue;
  final String label;

  static SentencePracticeDifficulty fromWireValue(Object? value) {
    return _enumFromWireValue(values, value, (item) => item.wireValue);
  }
}

enum SentencePracticeContentSource {
  topic('topic'),
  currentPlan('currentPlan'),
  languageLibrary('languageLibrary'),
  aiFallback('aiFallback');

  const SentencePracticeContentSource(this.wireValue);

  final String wireValue;

  static SentencePracticeContentSource fromWireValue(Object? value) {
    return _enumFromWireValue(values, value, (item) => item.wireValue);
  }
}

enum SentencePracticeSessionStatus {
  inProgress('inProgress'),
  completed('completed');

  const SentencePracticeSessionStatus(this.wireValue);

  final String wireValue;

  static SentencePracticeSessionStatus fromWireValue(Object? value) {
    return _enumFromWireValue(values, value, (item) => item.wireValue);
  }
}

enum SentencePracticeItemStatus {
  pending('pending'),
  completed('completed'),
  skipped('skipped');

  const SentencePracticeItemStatus(this.wireValue);

  final String wireValue;

  static SentencePracticeItemStatus fromWireValue(Object? value) {
    return _enumFromWireValue(values, value, (item) => item.wireValue);
  }
}

enum SentencePracticeInputMode {
  text('text'),
  voice('voice');

  const SentencePracticeInputMode(this.wireValue);

  final String wireValue;

  static SentencePracticeInputMode fromWireValue(Object? value) {
    return _enumFromWireValue(values, value, (item) => item.wireValue);
  }
}

enum SentencePracticeAttemptStatus {
  pending('pending'),
  graded('graded'),
  failed('failed');

  const SentencePracticeAttemptStatus(this.wireValue);

  final String wireValue;

  static SentencePracticeAttemptStatus fromWireValue(Object? value) {
    return _enumFromWireValue(values, value, (item) => item.wireValue);
  }
}

/// Exact question-type budget for one generated set.
class SentencePracticeTypePlan {
  const SentencePracticeTypePlan({
    required this.sentenceCount,
    required this.translationCount,
  });

  final int sentenceCount;
  final int translationCount;

  int get totalCount => sentenceCount + translationCount;

  SentencePracticeTypePlan copyWith({
    int? sentenceCount,
    int? translationCount,
  }) {
    return SentencePracticeTypePlan(
      sentenceCount: sentenceCount ?? this.sentenceCount,
      translationCount: translationCount ?? this.translationCount,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'sentenceCount': sentenceCount,
    'translationCount': translationCount,
  };

  factory SentencePracticeTypePlan.fromJson(Map<String, Object?> json) {
    return SentencePracticeTypePlan(
      sentenceCount: _requiredInt(json, 'sentenceCount'),
      translationCount: _requiredInt(json, 'translationCount'),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SentencePracticeTypePlan &&
          other.sentenceCount == sentenceCount &&
          other.translationCount == translationCount;

  @override
  int get hashCode => Object.hash(sentenceCount, translationCount);
}

/// Immutable snapshot of a generated question.
class SentencePracticeQuestionPrompt {
  const SentencePracticeQuestionPrompt({
    required this.type,
    this.targetExpression,
    this.targetExpressionGloss,
    this.situation,
    this.sourceText,
    required this.instruction,
    this.suggestedSentenceCount,
  });

  factory SentencePracticeQuestionPrompt.sentence({
    required String targetExpression,
    required String targetExpressionGloss,
    required String situation,
    required String instruction,
    required int suggestedSentenceCount,
  }) {
    return SentencePracticeQuestionPrompt(
      type: SentencePracticeQuestionType.sentence,
      targetExpression: targetExpression,
      targetExpressionGloss: targetExpressionGloss,
      situation: situation,
      instruction: instruction,
      suggestedSentenceCount: suggestedSentenceCount,
    );
  }

  factory SentencePracticeQuestionPrompt.translation({
    required String sourceText,
    required String instruction,
    String? situation,
  }) {
    return SentencePracticeQuestionPrompt(
      type: SentencePracticeQuestionType.translation,
      situation: situation,
      sourceText: sourceText,
      instruction: instruction,
    );
  }

  final SentencePracticeQuestionType type;
  final String? targetExpression;
  final String? targetExpressionGloss;
  final String? situation;
  final String? sourceText;
  final String instruction;
  final int? suggestedSentenceCount;

  SentencePracticeQuestionPrompt copyWith({
    SentencePracticeQuestionType? type,
    String? targetExpression,
    String? targetExpressionGloss,
    String? situation,
    String? sourceText,
    String? instruction,
    int? suggestedSentenceCount,
  }) {
    return SentencePracticeQuestionPrompt(
      type: type ?? this.type,
      targetExpression: targetExpression ?? this.targetExpression,
      targetExpressionGloss:
          targetExpressionGloss ?? this.targetExpressionGloss,
      situation: situation ?? this.situation,
      sourceText: sourceText ?? this.sourceText,
      instruction: instruction ?? this.instruction,
      suggestedSentenceCount:
          suggestedSentenceCount ?? this.suggestedSentenceCount,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'type': type.wireValue,
    'targetExpression': targetExpression,
    'targetExpressionGloss': targetExpressionGloss,
    'situation': situation,
    'sourceText': sourceText,
    'instruction': instruction,
    'suggestedSentenceCount': suggestedSentenceCount,
  };

  factory SentencePracticeQuestionPrompt.fromJson(Map<String, Object?> json) {
    final type = SentencePracticeQuestionType.fromWireValue(json['type']);
    final targetExpression = _optionalString(json, 'targetExpression');
    final targetExpressionGloss = _optionalString(
      json,
      'targetExpressionGloss',
    );
    final situation = _optionalString(json, 'situation');
    final sourceText = _optionalString(json, 'sourceText');
    final instruction = _requiredNonEmptyString(json, 'instruction');
    final suggestedSentenceCount = _optionalInt(json, 'suggestedSentenceCount');

    switch (type) {
      case SentencePracticeQuestionType.sentence:
        _requireNonEmpty(targetExpression, 'targetExpression');
        _requireNonEmpty(targetExpressionGloss, 'targetExpressionGloss');
        _requireNonEmpty(situation, 'situation');
        if (suggestedSentenceCount == null ||
            suggestedSentenceCount < 1 ||
            suggestedSentenceCount > 3) {
          throw const FormatException(
            'Sentence prompts need a suggestedSentenceCount from 1 to 3.',
          );
        }
      case SentencePracticeQuestionType.translation:
        _requireNonEmpty(sourceText, 'sourceText');
    }

    return SentencePracticeQuestionPrompt(
      type: type,
      targetExpression: targetExpression,
      targetExpressionGloss: targetExpressionGloss,
      situation: situation,
      sourceText: sourceText,
      instruction: instruction,
      suggestedSentenceCount: suggestedSentenceCount,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SentencePracticeQuestionPrompt &&
          other.type == type &&
          other.targetExpression == targetExpression &&
          other.targetExpressionGloss == targetExpressionGloss &&
          other.situation == situation &&
          other.sourceText == sourceText &&
          other.instruction == instruction &&
          other.suggestedSentenceCount == suggestedSentenceCount;

  @override
  int get hashCode => Object.hash(
    type,
    targetExpression,
    targetExpressionGloss,
    situation,
    sourceText,
    instruction,
    suggestedSentenceCount,
  );
}

/// Text-only feedback contract. Scores and pronunciation estimates are
/// deliberately outside the domain.
class SentencePracticeFeedback {
  const SentencePracticeFeedback({
    required this.taskFit,
    required this.grammar,
    required this.naturalness,
    required this.referenceAnswer,
  });

  final String taskFit;
  final String grammar;
  final String naturalness;
  final String referenceAnswer;

  SentencePracticeFeedback copyWith({
    String? taskFit,
    String? grammar,
    String? naturalness,
    String? referenceAnswer,
  }) {
    return SentencePracticeFeedback(
      taskFit: taskFit ?? this.taskFit,
      grammar: grammar ?? this.grammar,
      naturalness: naturalness ?? this.naturalness,
      referenceAnswer: referenceAnswer ?? this.referenceAnswer,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'taskFit': taskFit,
    'grammar': grammar,
    'naturalness': naturalness,
    'referenceAnswer': referenceAnswer,
  };

  factory SentencePracticeFeedback.fromJson(Map<String, Object?> json) {
    return SentencePracticeFeedback(
      taskFit: _requiredString(json, 'taskFit'),
      grammar: _requiredString(json, 'grammar'),
      naturalness: _requiredString(json, 'naturalness'),
      referenceAnswer: _requiredString(json, 'referenceAnswer'),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SentencePracticeFeedback &&
          other.taskFit == taskFit &&
          other.grammar == grammar &&
          other.naturalness == naturalness &&
          other.referenceAnswer == referenceAnswer;

  @override
  int get hashCode =>
      Object.hash(taskFit, grammar, naturalness, referenceAnswer);
}

class SentencePracticeSession {
  const SentencePracticeSession({
    required this.id,
    required this.languageCode,
    required this.languageName,
    required this.exerciseMode,
    required this.difficulty,
    required this.topic,
    required this.contentSource,
    required this.sourcePlanId,
    required this.questionCount,
    this.llmSnapshot,
    required this.status,
    required this.createdAt,
    required this.updatedAt,
    this.completedAt,
  });

  final String id;
  final String languageCode;
  final String languageName;
  final SentencePracticeExerciseMode exerciseMode;
  final SentencePracticeDifficulty difficulty;
  final String? topic;
  final SentencePracticeContentSource contentSource;
  final String? sourcePlanId;
  final int questionCount;
  final CloudEngineSnapshot? llmSnapshot;
  final SentencePracticeSessionStatus status;
  final DateTime createdAt;
  final DateTime updatedAt;
  final DateTime? completedAt;

  bool get isCompleted => status == SentencePracticeSessionStatus.completed;

  SentencePracticeSession copyWith({
    String? id,
    String? languageCode,
    String? languageName,
    SentencePracticeExerciseMode? exerciseMode,
    SentencePracticeDifficulty? difficulty,
    String? topic,
    bool clearTopic = false,
    SentencePracticeContentSource? contentSource,
    String? sourcePlanId,
    bool clearSourcePlanId = false,
    int? questionCount,
    CloudEngineSnapshot? llmSnapshot,
    SentencePracticeSessionStatus? status,
    DateTime? createdAt,
    DateTime? updatedAt,
    DateTime? completedAt,
    bool clearCompletedAt = false,
  }) {
    return SentencePracticeSession(
      id: id ?? this.id,
      languageCode: languageCode ?? this.languageCode,
      languageName: languageName ?? this.languageName,
      exerciseMode: exerciseMode ?? this.exerciseMode,
      difficulty: difficulty ?? this.difficulty,
      topic: clearTopic ? null : (topic ?? this.topic),
      contentSource: contentSource ?? this.contentSource,
      sourcePlanId: clearSourcePlanId
          ? null
          : (sourcePlanId ?? this.sourcePlanId),
      questionCount: questionCount ?? this.questionCount,
      llmSnapshot: llmSnapshot ?? this.llmSnapshot,
      status: status ?? this.status,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      completedAt: clearCompletedAt ? null : (completedAt ?? this.completedAt),
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'languageCode': languageCode,
    'languageName': languageName,
    'exerciseMode': exerciseMode.wireValue,
    'difficulty': difficulty.wireValue,
    'topic': topic,
    'contentSource': contentSource.wireValue,
    'sourcePlanId': sourcePlanId,
    'questionCount': questionCount,
    if (llmSnapshot != null) 'llmSnapshot': llmSnapshot!.toJson(),
    'status': status.wireValue,
    'createdAt': createdAt.toIso8601String(),
    'updatedAt': updatedAt.toIso8601String(),
    'completedAt': completedAt?.toIso8601String(),
  };

  factory SentencePracticeSession.fromJson(Map<String, Object?> json) {
    return SentencePracticeSession(
      id: _requiredString(json, 'id'),
      languageCode: _requiredString(json, 'languageCode'),
      languageName: _requiredString(json, 'languageName'),
      exerciseMode: SentencePracticeExerciseMode.fromWireValue(
        json['exerciseMode'],
      ),
      difficulty: SentencePracticeDifficulty.fromWireValue(json['difficulty']),
      topic: _optionalString(json, 'topic'),
      contentSource: SentencePracticeContentSource.fromWireValue(
        json['contentSource'],
      ),
      sourcePlanId: _optionalString(json, 'sourcePlanId'),
      questionCount: _requiredInt(json, 'questionCount'),
      llmSnapshot: json['llmSnapshot'] is Map
          ? CloudEngineSnapshot.fromJson(
              (json['llmSnapshot'] as Map).cast<String, Object?>(),
            )
          : null,
      status: SentencePracticeSessionStatus.fromWireValue(json['status']),
      createdAt: _requiredDateTime(json, 'createdAt'),
      updatedAt: _requiredDateTime(json, 'updatedAt'),
      completedAt: _optionalDateTime(json, 'completedAt'),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SentencePracticeSession &&
          other.id == id &&
          other.languageCode == languageCode &&
          other.languageName == languageName &&
          other.exerciseMode == exerciseMode &&
          other.difficulty == difficulty &&
          other.topic == topic &&
          other.contentSource == contentSource &&
          other.sourcePlanId == sourcePlanId &&
          other.questionCount == questionCount &&
          other.llmSnapshot?.toJson().toString() ==
              llmSnapshot?.toJson().toString() &&
          other.status == status &&
          other.createdAt == createdAt &&
          other.updatedAt == updatedAt &&
          other.completedAt == completedAt;

  @override
  int get hashCode => Object.hashAll(<Object?>[
    id,
    languageCode,
    languageName,
    exerciseMode,
    difficulty,
    topic,
    contentSource,
    sourcePlanId,
    questionCount,
    llmSnapshot?.toJson().toString(),
    status,
    createdAt,
    updatedAt,
    completedAt,
  ]);
}

class SentencePracticeItem {
  const SentencePracticeItem({
    required this.id,
    required this.sessionId,
    required this.sortIndex,
    required this.type,
    required this.prompt,
    required this.status,
    required this.createdAt,
    this.completedAt,
  });

  final String id;
  final String sessionId;
  final int sortIndex;
  final SentencePracticeQuestionType type;
  final SentencePracticeQuestionPrompt prompt;
  final SentencePracticeItemStatus status;
  final DateTime createdAt;
  final DateTime? completedAt;

  bool get isPending => status == SentencePracticeItemStatus.pending;
  bool get isCompleted => status == SentencePracticeItemStatus.completed;
  bool get isSkipped => status == SentencePracticeItemStatus.skipped;

  SentencePracticeItem copyWith({
    String? id,
    String? sessionId,
    int? sortIndex,
    SentencePracticeQuestionType? type,
    SentencePracticeQuestionPrompt? prompt,
    SentencePracticeItemStatus? status,
    DateTime? createdAt,
    DateTime? completedAt,
    bool clearCompletedAt = false,
  }) {
    return SentencePracticeItem(
      id: id ?? this.id,
      sessionId: sessionId ?? this.sessionId,
      sortIndex: sortIndex ?? this.sortIndex,
      type: type ?? this.type,
      prompt: prompt ?? this.prompt,
      status: status ?? this.status,
      createdAt: createdAt ?? this.createdAt,
      completedAt: clearCompletedAt ? null : (completedAt ?? this.completedAt),
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'sessionId': sessionId,
    'sortIndex': sortIndex,
    'type': type.wireValue,
    'prompt': prompt.toJson(),
    'status': status.wireValue,
    'createdAt': createdAt.toIso8601String(),
    'completedAt': completedAt?.toIso8601String(),
  };

  factory SentencePracticeItem.fromJson(Map<String, Object?> json) {
    final type = SentencePracticeQuestionType.fromWireValue(json['type']);
    final prompt = SentencePracticeQuestionPrompt.fromJson(
      _requiredMap(json, 'prompt'),
    );
    if (type != prompt.type) {
      throw const FormatException('Item type must match the prompt type.');
    }
    return SentencePracticeItem(
      id: _requiredString(json, 'id'),
      sessionId: _requiredString(json, 'sessionId'),
      sortIndex: _requiredInt(json, 'sortIndex'),
      type: type,
      prompt: prompt,
      status: SentencePracticeItemStatus.fromWireValue(json['status']),
      createdAt: _requiredDateTime(json, 'createdAt'),
      completedAt: _optionalDateTime(json, 'completedAt'),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SentencePracticeItem &&
          other.id == id &&
          other.sessionId == sessionId &&
          other.sortIndex == sortIndex &&
          other.type == type &&
          other.prompt == prompt &&
          other.status == status &&
          other.createdAt == createdAt &&
          other.completedAt == completedAt;

  @override
  int get hashCode => Object.hash(
    id,
    sessionId,
    sortIndex,
    type,
    prompt,
    status,
    createdAt,
    completedAt,
  );
}

class SentencePracticeAttempt {
  const SentencePracticeAttempt({
    required this.id,
    required this.itemId,
    required this.attemptNumber,
    required this.inputMode,
    required this.answerText,
    required this.referenceViewedBeforeAttempt,
    required this.status,
    required this.createdAt,
    this.feedback,
    this.gradedAt,
  });

  final String id;
  final String itemId;
  final int attemptNumber;
  final SentencePracticeInputMode inputMode;
  final String answerText;
  final bool referenceViewedBeforeAttempt;
  final SentencePracticeAttemptStatus status;
  final SentencePracticeFeedback? feedback;
  final DateTime createdAt;
  final DateTime? gradedAt;

  SentencePracticeAttempt copyWith({
    String? id,
    String? itemId,
    int? attemptNumber,
    SentencePracticeInputMode? inputMode,
    String? answerText,
    bool? referenceViewedBeforeAttempt,
    SentencePracticeAttemptStatus? status,
    SentencePracticeFeedback? feedback,
    bool clearFeedback = false,
    DateTime? createdAt,
    DateTime? gradedAt,
    bool clearGradedAt = false,
  }) {
    return SentencePracticeAttempt(
      id: id ?? this.id,
      itemId: itemId ?? this.itemId,
      attemptNumber: attemptNumber ?? this.attemptNumber,
      inputMode: inputMode ?? this.inputMode,
      answerText: answerText ?? this.answerText,
      referenceViewedBeforeAttempt:
          referenceViewedBeforeAttempt ?? this.referenceViewedBeforeAttempt,
      status: status ?? this.status,
      feedback: clearFeedback ? null : (feedback ?? this.feedback),
      createdAt: createdAt ?? this.createdAt,
      gradedAt: clearGradedAt ? null : (gradedAt ?? this.gradedAt),
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'itemId': itemId,
    'attemptNumber': attemptNumber,
    'inputMode': inputMode.wireValue,
    'answerText': answerText,
    'referenceViewedBeforeAttempt': referenceViewedBeforeAttempt,
    'status': status.wireValue,
    'feedback': feedback?.toJson(),
    'createdAt': createdAt.toIso8601String(),
    'gradedAt': gradedAt?.toIso8601String(),
  };

  factory SentencePracticeAttempt.fromJson(Map<String, Object?> json) {
    final feedbackJson = json['feedback'];
    return SentencePracticeAttempt(
      id: _requiredString(json, 'id'),
      itemId: _requiredString(json, 'itemId'),
      attemptNumber: _requiredInt(json, 'attemptNumber'),
      inputMode: SentencePracticeInputMode.fromWireValue(json['inputMode']),
      answerText: _requiredString(json, 'answerText'),
      referenceViewedBeforeAttempt: _requiredBool(
        json,
        'referenceViewedBeforeAttempt',
      ),
      status: SentencePracticeAttemptStatus.fromWireValue(json['status']),
      feedback: feedbackJson == null
          ? null
          : SentencePracticeFeedback.fromJson(_asMap(feedbackJson, 'feedback')),
      createdAt: _requiredDateTime(json, 'createdAt'),
      gradedAt: _optionalDateTime(json, 'gradedAt'),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SentencePracticeAttempt &&
          other.id == id &&
          other.itemId == itemId &&
          other.attemptNumber == attemptNumber &&
          other.inputMode == inputMode &&
          other.answerText == answerText &&
          other.referenceViewedBeforeAttempt == referenceViewedBeforeAttempt &&
          other.status == status &&
          other.feedback == feedback &&
          other.createdAt == createdAt &&
          other.gradedAt == gradedAt;

  @override
  int get hashCode => Object.hash(
    id,
    itemId,
    attemptNumber,
    inputMode,
    answerText,
    referenceViewedBeforeAttempt,
    status,
    feedback,
    createdAt,
    gradedAt,
  );
}

/// One session and all its questions and attempts, with stable collection
/// ordering preserved by the repository.
class SentencePracticeSessionSnapshot {
  SentencePracticeSessionSnapshot({
    required this.session,
    required List<SentencePracticeItem> items,
    required List<SentencePracticeAttempt> attempts,
  }) : items = List<SentencePracticeItem>.unmodifiable(items),
       attempts = List<SentencePracticeAttempt>.unmodifiable(attempts);

  final SentencePracticeSession session;
  final List<SentencePracticeItem> items;
  final List<SentencePracticeAttempt> attempts;

  SentencePracticeSessionSnapshot copyWith({
    SentencePracticeSession? session,
    List<SentencePracticeItem>? items,
    List<SentencePracticeAttempt>? attempts,
  }) {
    return SentencePracticeSessionSnapshot(
      session: session ?? this.session,
      items: items ?? this.items,
      attempts: attempts ?? this.attempts,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'session': session.toJson(),
    'items': items.map((item) => item.toJson()).toList(growable: false),
    'attempts': attempts
        .map((attempt) => attempt.toJson())
        .toList(growable: false),
  };

  factory SentencePracticeSessionSnapshot.fromJson(Map<String, Object?> json) {
    return SentencePracticeSessionSnapshot(
      session: SentencePracticeSession.fromJson(_requiredMap(json, 'session')),
      items: _requiredList(json, 'items')
          .map((item) => SentencePracticeItem.fromJson(_asMap(item, 'items')))
          .toList(growable: false),
      attempts: _requiredList(json, 'attempts')
          .map(
            (attempt) =>
                SentencePracticeAttempt.fromJson(_asMap(attempt, 'attempts')),
          )
          .toList(growable: false),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SentencePracticeSessionSnapshot &&
          other.session == session &&
          _listEquals(other.items, items) &&
          _listEquals(other.attempts, attempts);

  @override
  int get hashCode =>
      Object.hash(session, Object.hashAll(items), Object.hashAll(attempts));
}

/// Factual counts used by the history list. No aggregate score is stored.
class SentencePracticeSessionSummary {
  const SentencePracticeSessionSummary({
    required this.sessionId,
    required this.languageCode,
    required this.languageName,
    required this.exerciseMode,
    required this.difficulty,
    required this.topic,
    required this.questionCount,
    this.llmSnapshot,
    required this.status,
    required this.createdAt,
    required this.updatedAt,
    required this.answeredItemCount,
    required this.skippedItemCount,
    required this.attemptCount,
    required this.retryCount,
  });

  final String sessionId;
  final String languageCode;
  final String languageName;
  final SentencePracticeExerciseMode exerciseMode;
  final SentencePracticeDifficulty difficulty;
  final String? topic;
  final int questionCount;
  final CloudEngineSnapshot? llmSnapshot;
  final SentencePracticeSessionStatus status;
  final DateTime createdAt;
  final DateTime updatedAt;
  final int answeredItemCount;
  final int skippedItemCount;
  final int attemptCount;
  final int retryCount;

  SentencePracticeSessionSummary copyWith({
    String? sessionId,
    String? languageCode,
    String? languageName,
    SentencePracticeExerciseMode? exerciseMode,
    SentencePracticeDifficulty? difficulty,
    String? topic,
    bool clearTopic = false,
    int? questionCount,
    CloudEngineSnapshot? llmSnapshot,
    SentencePracticeSessionStatus? status,
    DateTime? createdAt,
    DateTime? updatedAt,
    int? answeredItemCount,
    int? skippedItemCount,
    int? attemptCount,
    int? retryCount,
  }) {
    return SentencePracticeSessionSummary(
      sessionId: sessionId ?? this.sessionId,
      languageCode: languageCode ?? this.languageCode,
      languageName: languageName ?? this.languageName,
      exerciseMode: exerciseMode ?? this.exerciseMode,
      difficulty: difficulty ?? this.difficulty,
      topic: clearTopic ? null : (topic ?? this.topic),
      questionCount: questionCount ?? this.questionCount,
      llmSnapshot: llmSnapshot ?? this.llmSnapshot,
      status: status ?? this.status,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      answeredItemCount: answeredItemCount ?? this.answeredItemCount,
      skippedItemCount: skippedItemCount ?? this.skippedItemCount,
      attemptCount: attemptCount ?? this.attemptCount,
      retryCount: retryCount ?? this.retryCount,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'sessionId': sessionId,
    'languageCode': languageCode,
    'languageName': languageName,
    'exerciseMode': exerciseMode.wireValue,
    'difficulty': difficulty.wireValue,
    'topic': topic,
    'questionCount': questionCount,
    if (llmSnapshot != null) 'llmSnapshot': llmSnapshot!.toJson(),
    'status': status.wireValue,
    'createdAt': createdAt.toIso8601String(),
    'updatedAt': updatedAt.toIso8601String(),
    'answeredItemCount': answeredItemCount,
    'skippedItemCount': skippedItemCount,
    'attemptCount': attemptCount,
    'retryCount': retryCount,
  };

  factory SentencePracticeSessionSummary.fromJson(Map<String, Object?> json) {
    return SentencePracticeSessionSummary(
      sessionId: _requiredString(json, 'sessionId'),
      languageCode: _requiredString(json, 'languageCode'),
      languageName: _requiredString(json, 'languageName'),
      exerciseMode: SentencePracticeExerciseMode.fromWireValue(
        json['exerciseMode'],
      ),
      difficulty: SentencePracticeDifficulty.fromWireValue(json['difficulty']),
      topic: _optionalString(json, 'topic'),
      questionCount: _requiredInt(json, 'questionCount'),
      llmSnapshot: json['llmSnapshot'] is Map
          ? CloudEngineSnapshot.fromJson(
              (json['llmSnapshot'] as Map).cast<String, Object?>(),
            )
          : null,
      status: SentencePracticeSessionStatus.fromWireValue(json['status']),
      createdAt: _requiredDateTime(json, 'createdAt'),
      updatedAt: _requiredDateTime(json, 'updatedAt'),
      answeredItemCount: _requiredInt(json, 'answeredItemCount'),
      skippedItemCount: _requiredInt(json, 'skippedItemCount'),
      attemptCount: _requiredInt(json, 'attemptCount'),
      retryCount: _requiredInt(json, 'retryCount'),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SentencePracticeSessionSummary &&
          other.sessionId == sessionId &&
          other.languageCode == languageCode &&
          other.languageName == languageName &&
          other.exerciseMode == exerciseMode &&
          other.difficulty == difficulty &&
          other.topic == topic &&
          other.questionCount == questionCount &&
          other.llmSnapshot?.toJson().toString() ==
              llmSnapshot?.toJson().toString() &&
          other.status == status &&
          other.createdAt == createdAt &&
          other.updatedAt == updatedAt &&
          other.answeredItemCount == answeredItemCount &&
          other.skippedItemCount == skippedItemCount &&
          other.attemptCount == attemptCount &&
          other.retryCount == retryCount;

  @override
  int get hashCode => Object.hashAll(<Object?>[
    sessionId,
    languageCode,
    languageName,
    exerciseMode,
    difficulty,
    topic,
    questionCount,
    llmSnapshot?.toJson().toString(),
    status,
    createdAt,
    updatedAt,
    answeredItemCount,
    skippedItemCount,
    attemptCount,
    retryCount,
  ]);
}

/// Throws when local configuration is outside the supported product bounds.
void validateSentencePracticeConfig(SentencePracticeConfig config) {
  if (config.languageCode.trim().isEmpty) {
    throw const SentencePracticeValidationException('目标语言不能为空');
  }
  if (config.languageName.trim().isEmpty) {
    throw const SentencePracticeValidationException('目标语言名称不能为空');
  }
  if (config.questionCount < sentencePracticeMinQuestionCount ||
      config.questionCount > sentencePracticeMaxQuestionCount) {
    throw const SentencePracticeValidationException('题目数必须在 1 到 10 之间');
  }
  if (config.topic.runes.length > sentencePracticeMaxTopicRunes) {
    throw const SentencePracticeValidationException('题材不能超过 60 个字符');
  }
  if (_isChineseLanguage(config.languageCode) &&
      config.exerciseMode != SentencePracticeExerciseMode.sentence) {
    throw const SentencePracticeValidationException('中文目标语言只允许造句题型');
  }
}

/// Computes the exact question-type budget for a valid practice size.
SentencePracticeTypePlan questionTypePlan(
  SentencePracticeExerciseMode mode,
  int questionCount,
) {
  if (questionCount < sentencePracticeMinQuestionCount ||
      questionCount > sentencePracticeMaxQuestionCount) {
    throw const SentencePracticeValidationException('题目数必须在 1 到 10 之间');
  }

  return switch (mode) {
    SentencePracticeExerciseMode.sentence => SentencePracticeTypePlan(
      sentenceCount: questionCount,
      translationCount: 0,
    ),
    SentencePracticeExerciseMode.translation => SentencePracticeTypePlan(
      sentenceCount: 0,
      translationCount: questionCount,
    ),
    SentencePracticeExerciseMode.mixed => SentencePracticeTypePlan(
      sentenceCount: questionCount - (questionCount ~/ 2),
      translationCount: questionCount ~/ 2,
    ),
  };
}

bool _isChineseLanguage(String languageCode) {
  final normalized = languageCode.trim().toLowerCase().replaceAll('_', '-');
  return normalized == 'zh' || normalized.startsWith('zh-');
}

T _enumFromWireValue<T extends Enum>(
  List<T> values,
  Object? value,
  String Function(T item) wireValue,
) {
  if (value is String) {
    for (final item in values) {
      if (wireValue(item) == value) {
        return item;
      }
    }
  }
  throw FormatException('Unknown enum value: $value');
}

String _requiredString(Map<String, Object?> json, String key) {
  final value = json[key];
  if (value is! String) {
    throw FormatException('Expected "$key" to be a string.');
  }
  return value;
}

String _requiredNonEmptyString(Map<String, Object?> json, String key) {
  final value = _requiredString(json, key);
  return _requireNonEmpty(value, key);
}

String _requireNonEmpty(String? value, String key) {
  if (value == null || value.trim().isEmpty) {
    throw FormatException('Expected "$key" to be non-empty.');
  }
  return value;
}

String? _optionalString(Map<String, Object?> json, String key) {
  final value = json[key];
  if (value == null) {
    return null;
  }
  if (value is! String) {
    throw FormatException('Expected "$key" to be a string or null.');
  }
  return value;
}

int _requiredInt(Map<String, Object?> json, String key) {
  final value = json[key];
  if (value is! int) {
    throw FormatException('Expected "$key" to be an integer.');
  }
  return value;
}

int? _optionalInt(Map<String, Object?> json, String key) {
  final value = json[key];
  if (value == null) {
    return null;
  }
  if (value is! int) {
    throw FormatException('Expected "$key" to be an integer or null.');
  }
  return value;
}

bool _requiredBool(Map<String, Object?> json, String key) {
  final value = json[key];
  if (value is! bool) {
    throw FormatException('Expected "$key" to be a boolean.');
  }
  return value;
}

DateTime _requiredDateTime(Map<String, Object?> json, String key) {
  final value = _requiredString(json, key);
  final parsed = DateTime.tryParse(value);
  if (parsed == null) {
    throw FormatException('Expected "$key" to be an ISO-8601 date-time.');
  }
  return parsed;
}

DateTime? _optionalDateTime(Map<String, Object?> json, String key) {
  final value = _optionalString(json, key);
  if (value == null) {
    return null;
  }
  final parsed = DateTime.tryParse(value);
  if (parsed == null) {
    throw FormatException('Expected "$key" to be an ISO-8601 date-time.');
  }
  return parsed;
}

Map<String, Object?> _requiredMap(Map<String, Object?> json, String key) {
  return _asMap(json[key], key);
}

Map<String, Object?> _asMap(Object? value, String key) {
  if (value is! Map) {
    throw FormatException('Expected "$key" to be an object.');
  }
  return value.cast<String, Object?>();
}

List<Object?> _requiredList(Map<String, Object?> json, String key) {
  final value = json[key];
  if (value is! List) {
    throw FormatException('Expected "$key" to be an array.');
  }
  return value.cast<Object?>();
}

bool _listEquals<T>(List<T> left, List<T> right) {
  if (identical(left, right)) {
    return true;
  }
  if (left.length != right.length) {
    return false;
  }
  for (var index = 0; index < left.length; index++) {
    if (left[index] != right[index]) {
      return false;
    }
  }
  return true;
}
