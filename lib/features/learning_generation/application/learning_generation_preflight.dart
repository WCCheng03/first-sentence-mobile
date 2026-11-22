import '../../../core/io/device_file_gateway.dart';
import '../../local_learning/domain/learning_models.dart';
import '../data/learning_material_reader.dart';
import '../domain/learning_material_chunker.dart';
import '../domain/learning_material_models.dart';

/// Local-only result of preparing one source before any model request.
class LearningGenerationPreflightResult {
  LearningGenerationPreflightResult({
    required this.source,
    required List<LearningMaterialChunk> chunks,
  }) : chunks = List<LearningMaterialChunk>.unmodifiable(chunks);

  final ExtractedLearningMaterial source;
  final List<LearningMaterialChunk> chunks;

  /// At least one word-extraction call per chunk; empty word lists are a
  /// legal result, so no further calls are guaranteed.
  int get minimumModelRequests => chunks.length;

  /// Upper bound without network retries, assuming at most 20 words per
  /// chunk: 1 extraction + 20 x (word generation + word review) = 41.
  int get maximumRequestsWithoutNetworkRetry => chunks.length * 41;

  /// Upper bound with one network retry per request: the 41 calls above plus
  /// 21 retries (one per word plus one for the extraction call) = 62.
  int get maximumRequestsWithNetworkRetry => chunks.length * 62;
}

/// Extracts and chunks one selected file without contacting a model.
class LearningGenerationPreflight {
  const LearningGenerationPreflight({
    required this.reader,
    required this.chunker,
  });

  final LearningMaterialReader reader;
  final LearningMaterialChunker chunker;

  Future<LearningGenerationPreflightResult> prepare(
    PickedDeviceFile file,
    LearningLanguage language,
  ) async {
    final source = await reader.read(file);
    final chunks = chunker.chunk(source.text);
    return LearningGenerationPreflightResult(source: source, chunks: chunks);
  }
}
