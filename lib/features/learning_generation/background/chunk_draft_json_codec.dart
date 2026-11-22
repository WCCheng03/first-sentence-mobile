import '../../local_learning/domain/learning_models.dart';
import '../domain/chunk_draft_decoder.dart';
import '../domain/chunk_draft_models.dart';
import '../domain/reviewed_chunk_draft.dart';

/// Serializes the generated chunk contract for the encrypted task journal.
///
/// Decoding deliberately delegates to [ChunkDraftDecoder] so persisted drafts
/// cannot bypass the same structural and semantic validation as live output.
class ChunkDraftJsonCodec {
  const ChunkDraftJsonCodec();

  Map<String, Object?> encode(ChunkDraft draft) {
    return <String, Object?>{
      'title': draft.title,
      'description': draft.description,
      'language': <String, Object?>{
        'code': draft.language.code,
        'name': draft.language.name,
        'nativeName': draft.language.nativeName,
      },
      'words': draft.words.map(_wordToJson).toList(growable: false),
    };
  }

  ChunkDraft decode(Map<String, Object?> json) {
    return const ChunkDraftDecoder().decode(json);
  }

  Map<String, Object?> encodeReviewed(ReviewedChunkDraft draft) {
    return <String, Object?>{
      'initial': encode(draft.initial),
      'reviewed': encode(draft.reviewed),
    };
  }

  ReviewedChunkDraft decodeReviewed(Map<String, Object?> json) {
    final initial = json['initial'];
    final reviewed = json['reviewed'];
    if (initial is! Map || reviewed is! Map) {
      throw const FormatException('Invalid reviewed chunk draft.');
    }
    return ReviewedChunkDraft(
      initial: decode(initial.cast<String, Object?>()),
      reviewed: decode(reviewed.cast<String, Object?>()),
    );
  }

  Map<String, Object?> _wordToJson(ChunkWordDraft word) {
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
              'options': question.type == LearningQuestionType.choice
                  ? question.options
                  : null,
              'answers': question.answers,
              'explanation': question.explanation,
              'caseSensitive': question.type == LearningQuestionType.choice
                  ? null
                  : question.caseSensitive,
              'formKey': question.formKey,
            },
          )
          .toList(growable: false),
    };
  }
}
