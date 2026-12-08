import 'dart:convert';

import 'sentence_practice_content_resolver.dart';
import 'sentence_practice_models.dart';

const Set<String> _rootFields = {'questions'};
const Set<String> _questionFields = {
  'type',
  'targetExpression',
  'targetExpressionGloss',
  'situation',
  'sourceText',
  'instruction',
  'suggestedSentenceCount',
};

/// Strictly decodes one generated sentence-practice question set.
class SentencePracticeQuestionDecoder {
  const SentencePracticeQuestionDecoder();

  List<SentencePracticeQuestionPrompt> decode(
    Object? raw, {
    required SentencePracticeConfig config,
    required SentencePracticeSourceSelection source,
    required SentencePracticeTypePlan expectedPlan,
  }) {
    final root = _readRoot(raw);
    _requireExactFields(root, _rootFields, 'root');

    final rawQuestions = root['questions'];
    if (rawQuestions is! List) {
      throw const FormatException('questions must be an array');
    }
    if (rawQuestions.length != expectedPlan.totalCount) {
      throw const FormatException('question count does not match the plan');
    }

    final prompts = <SentencePracticeQuestionPrompt>[];
    final stems = <String>{};
    var sentenceCount = 0;
    var translationCount = 0;
    for (var index = 0; index < rawQuestions.length; index++) {
      final value = rawQuestions[index];
      if (value is! Map) {
        throw FormatException('questions[$index] must be an object');
      }
      final item = _asStringKeyedMap(value);
      _requireExactFields(item, _questionFields, 'questions[$index]');
      final prompt = _decodeQuestion(item, index);
      final stem = _stemFor(prompt);
      if (!stems.add(stem)) {
        throw FormatException('questions[$index] repeats an earlier stem');
      }
      prompts.add(prompt);
      switch (prompt.type) {
        case SentencePracticeQuestionType.sentence:
          sentenceCount++;
        case SentencePracticeQuestionType.translation:
          translationCount++;
      }
    }

    if (sentenceCount != expectedPlan.sentenceCount ||
        translationCount != expectedPlan.translationCount) {
      throw const FormatException('question types do not match the plan');
    }
    if (_isChineseLanguage(config.languageCode) && translationCount > 0) {
      throw const FormatException('Chinese cannot use translation prompts');
    }
    _validateLocalTargetExpressions(prompts, source);
    _validateDifficultySentenceCounts(prompts, config.difficulty);

    return List<SentencePracticeQuestionPrompt>.unmodifiable(prompts);
  }

  void _validateLocalTargetExpressions(
    List<SentencePracticeQuestionPrompt> prompts,
    SentencePracticeSourceSelection source,
  ) {
    if (source.contentSource != SentencePracticeContentSource.currentPlan &&
        source.contentSource != SentencePracticeContentSource.languageLibrary) {
      return;
    }
    final sentencePrompts = prompts.where(
      (prompt) => prompt.type == SentencePracticeQuestionType.sentence,
    );
    if (sentencePrompts.isEmpty) {
      return;
    }
    final candidates = source.targetWords
        .map((word) => _identity(word.headword))
        .where((value) => value.isNotEmpty)
        .toSet();
    if (candidates.isEmpty) {
      throw const FormatException(
        'local sources require at least one target candidate',
      );
    }
    for (final prompt in sentencePrompts) {
      final target = _identity(prompt.targetExpression!);
      if (!candidates.contains(target)) {
        throw const FormatException(
          'sentence target must match a local source candidate',
        );
      }
    }
  }

  void _validateDifficultySentenceCounts(
    List<SentencePracticeQuestionPrompt> prompts,
    SentencePracticeDifficulty difficulty,
  ) {
    final range = switch (difficulty) {
      SentencePracticeDifficulty.a1 => (min: 1, max: 1),
      SentencePracticeDifficulty.a2 => (min: 1, max: 2),
      SentencePracticeDifficulty.b1 => (min: 2, max: 2),
      SentencePracticeDifficulty.b2 => (min: 2, max: 3),
      SentencePracticeDifficulty.c1 => (min: 3, max: 3),
    };
    for (final prompt in prompts) {
      if (prompt.type != SentencePracticeQuestionType.sentence) {
        continue;
      }
      final count = prompt.suggestedSentenceCount;
      if (count == null || count < range.min || count > range.max) {
        throw const FormatException(
          'suggested sentence count does not match the difficulty',
        );
      }
    }
  }

  SentencePracticeQuestionPrompt _decodeQuestion(
    Map<String, Object?> item,
    int index,
  ) {
    final rawType = item['type'];
    if (rawType is! String) {
      throw FormatException('questions[$index].type must be a string');
    }
    final type = switch (rawType) {
      'sentence' => SentencePracticeQuestionType.sentence,
      'translation' => SentencePracticeQuestionType.translation,
      _ => throw FormatException('questions[$index].type is unsupported'),
    };
    final instruction = _requiredText(
      item,
      'instruction',
      'questions[$index].instruction',
    );

    switch (type) {
      case SentencePracticeQuestionType.sentence:
        final targetExpression = _requiredText(
          item,
          'targetExpression',
          'questions[$index].targetExpression',
        );
        final targetExpressionGloss = _requiredText(
          item,
          'targetExpressionGloss',
          'questions[$index].targetExpressionGloss',
        );
        final situation = _requiredText(
          item,
          'situation',
          'questions[$index].situation',
        );
        if (_optionalText(item, 'sourceText', 'questions[$index].sourceText') !=
            null) {
          throw FormatException(
            'questions[$index].sourceText must be null for sentence prompts',
          );
        }
        final suggestedSentenceCount = _requiredSentenceCount(
          item,
          'suggestedSentenceCount',
          'questions[$index].suggestedSentenceCount',
        );
        return SentencePracticeQuestionPrompt.sentence(
          targetExpression: targetExpression,
          targetExpressionGloss: targetExpressionGloss,
          situation: situation,
          instruction: instruction,
          suggestedSentenceCount: suggestedSentenceCount,
        );
      case SentencePracticeQuestionType.translation:
        if (_optionalText(
              item,
              'targetExpression',
              'questions[$index].targetExpression',
            ) !=
            null) {
          throw FormatException(
            'questions[$index].targetExpression must be null for translation prompts',
          );
        }
        if (_optionalText(
              item,
              'targetExpressionGloss',
              'questions[$index].targetExpressionGloss',
            ) !=
            null) {
          throw FormatException(
            'questions[$index].targetExpressionGloss must be null for translation prompts',
          );
        }
        final situation = _optionalText(
          item,
          'situation',
          'questions[$index].situation',
        );
        final sourceText = _requiredText(
          item,
          'sourceText',
          'questions[$index].sourceText',
        );
        if (!_containsCjkIdeograph(sourceText)) {
          throw FormatException(
            'questions[$index].sourceText must contain Chinese text',
          );
        }
        final rawCount = item['suggestedSentenceCount'];
        if (rawCount != null) {
          throw FormatException(
            'questions[$index].suggestedSentenceCount must be null for translation prompts',
          );
        }
        return SentencePracticeQuestionPrompt.translation(
          sourceText: sourceText,
          instruction: instruction,
          situation: situation,
        );
    }
  }

  Map<String, Object?> _readRoot(Object? raw) {
    if (raw is Map) {
      return _asStringKeyedMap(raw);
    }
    if (raw is! String) {
      throw const FormatException('root must be a JSON object');
    }
    final source = raw.trim();
    if (source.isEmpty) {
      throw const FormatException('root is empty');
    }
    Object? decoded;
    try {
      decoded = jsonDecode(source);
    } on FormatException {
      throw const FormatException('root is not valid JSON');
    }
    if (decoded is! Map) {
      throw const FormatException('root must be a JSON object');
    }
    return _asStringKeyedMap(decoded);
  }

  void _requireExactFields(
    Map<String, Object?> value,
    Set<String> expected,
    String path,
  ) {
    final actual = value.keys.toSet();
    if (actual.length != expected.length || !actual.containsAll(expected)) {
      throw FormatException('$path has missing or unknown fields');
    }
  }

  String _requiredText(Map<String, Object?> value, String key, String path) {
    final result = _optionalText(value, key, path);
    if (result == null) {
      throw FormatException('$path must not be null');
    }
    return result;
  }

  String? _optionalText(Map<String, Object?> value, String key, String path) {
    final raw = value[key];
    if (raw == null) {
      return null;
    }
    if (raw is! String || raw.trim().isEmpty) {
      throw FormatException('$path must be a non-empty string or null');
    }
    return raw.trim();
  }

  int _requiredSentenceCount(
    Map<String, Object?> value,
    String key,
    String path,
  ) {
    final raw = value[key];
    if (raw is! int || raw < 1 || raw > 3) {
      throw FormatException('$path must be an integer from 1 to 3');
    }
    return raw;
  }

  String _stemFor(SentencePracticeQuestionPrompt prompt) {
    return switch (prompt.type) {
      SentencePracticeQuestionType.sentence =>
        'sentence:${_identity(prompt.targetExpression!)}:'
            '${_identity(prompt.situation!)}',
      SentencePracticeQuestionType.translation =>
        'translation:${_identity(prompt.sourceText!)}',
    };
  }

  String _identity(String value) =>
      value.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
}

Map<String, Object?> _asStringKeyedMap(Map<dynamic, dynamic> source) {
  final result = <String, Object?>{};
  for (final entry in source.entries) {
    final key = entry.key;
    if (key is! String) {
      throw const FormatException('JSON object keys must be strings');
    }
    result[key] = entry.value;
  }
  return result;
}

bool _isChineseLanguage(String languageCode) {
  final normalized = languageCode.trim().toLowerCase().replaceAll('_', '-');
  return normalized == 'zh' || normalized.startsWith('zh-');
}

bool _containsCjkIdeograph(String value) {
  return value.runes.any((rune) {
    return (rune >= 0x3400 && rune <= 0x4DBF) ||
        (rune >= 0x4E00 && rune <= 0x9FFF) ||
        (rune >= 0xF900 && rune <= 0xFAFF) ||
        (rune >= 0x20000 && rune <= 0x2FA1F) ||
        (rune >= 0x30000 && rune <= 0x3134F);
  });
}
