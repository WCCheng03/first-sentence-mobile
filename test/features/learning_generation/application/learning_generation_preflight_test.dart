import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/io/device_file_gateway.dart';
import 'package:first_sentence_mobile/features/learning_generation/application/learning_generation_preflight.dart';
import 'package:first_sentence_mobile/features/learning_generation/data/learning_material_reader.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_material_chunker.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';

const String twoChunkText = 'abcdefgh';

void main() {
  test('preflight reports exact segment and request bounds', () async {
    final preflight = LearningGenerationPreflight(
      reader: DefaultLearningMaterialReader(),
      chunker: const LearningMaterialChunker(
        targetChars: 4,
        maxChars: 4,
        overlapChars: 0,
      ),
    );

    final result = await preflight.prepare(
      PickedDeviceFile(
        fileName: 'lesson.txt',
        bytes: Uint8List.fromList(utf8.encode(twoChunkText)),
      ),
      const LearningLanguage(code: 'en', name: '英语'),
    );

    expect(result.chunks, hasLength(2));
    expect(result.minimumModelRequests, 2);
    expect(result.maximumRequestsWithoutNetworkRetry, 82);
    expect(result.maximumRequestsWithNetworkRetry, 124);
    expect(result.source.sha256, hasLength(64));
  });
}
