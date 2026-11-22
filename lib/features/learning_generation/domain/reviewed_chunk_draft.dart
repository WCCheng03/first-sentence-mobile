import 'dart:convert';

import 'chunk_draft_models.dart';

/// One chunk before and after the automatic source-based review pass.
class ReviewedChunkDraft {
  const ReviewedChunkDraft({required this.initial, required this.reviewed});

  final ChunkDraft initial;
  final ChunkDraft reviewed;
}

/// Counts words whose canonical JSON changed between initial generation and
/// automatic review. This is display metadata, not a quality guarantee.
int countReviewChangedWords(List<ReviewedChunkDraft> chunks) {
  var changed = 0;
  for (final chunk in chunks) {
    final initial = chunk.initial.words;
    final reviewed = chunk.reviewed.words;
    changed += (initial.length - reviewed.length).abs();
    final shared = initial.length < reviewed.length
        ? initial.length
        : reviewed.length;
    for (var index = 0; index < shared; index++) {
      if (jsonEncode(_canonicalWord(initial[index])) !=
          jsonEncode(_canonicalWord(reviewed[index]))) {
        changed++;
      }
    }
  }
  return changed;
}

Map<String, Object?> _canonicalWord(ChunkWordDraft word) {
  return <String, Object?>{
    'headword': word.headword,
    'reading': word.reading,
    'partOfSpeech': word.partOfSpeech,
    'definitions': word.definitions,
    'examples': word.examples
        .map(
          (example) => <String, Object?>{
            'text': example.text,
            'translation': example.translation,
          },
        )
        .toList(growable: false),
    'senseKey': word.senseKey,
    'forms': word.forms
        .map(
          (form) => <String, Object?>{
            'key': form.key,
            'text': form.text,
            'label': form.label,
          },
        )
        .toList(growable: false),
    'questions': word.questions
        .map(
          (question) => <String, Object?>{
            'type': question.type.jsonValue,
            'stem': question.stem,
            'options': question.options,
            'answers': question.answers,
            'explanation': question.explanation,
            'caseSensitive': question.caseSensitive,
            'formKey': question.formKey,
          },
        )
        .toList(growable: false),
  };
}
