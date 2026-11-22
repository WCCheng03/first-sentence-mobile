import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/io/device_file_gateway.dart';
import 'package:first_sentence_mobile/features/learning_generation/data/text_learning_material_decoder.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_generation_errors.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_material_models.dart';

void main() {
  test('file kinds are case insensitive and markdown has md source kind', () {
    expect(
      LearningMaterialKind.fromFileName('NOTES.PDF'),
      LearningMaterialKind.pdf,
    );
    expect(
      LearningMaterialKind.fromFileName('notes.TxT'),
      LearningMaterialKind.txt,
    );
    expect(LearningMaterialKind.fromFileName('notes.MD')?.sourceKind, 'md');
    expect(LearningMaterialKind.fromFileName('notes.docx'), isNull);
  });
  test('text decoder accepts UTF-8 BOM and normalizes CRLF', () {
    final file = PickedDeviceFile(
      fileName: 'notes.txt',
      bytes: Uint8List.fromList(utf8.encode('\uFEFFline 1\r\nline 2\r\n')),
    );
    final result = Utf8TextLearningMaterialDecoder().decode(
      file,
      LearningMaterialKind.txt,
    );
    expect(result.text, 'line 1\nline 2');
    expect(result.kind, LearningMaterialKind.txt);
  });

  test('text decoder removes NUL and collapses consecutive blank lines', () {
    final file = PickedDeviceFile(
      fileName: 'notes.md',
      bytes: Uint8List.fromList(utf8.encode('title\u0000\r\n\r\n\r\nbody')),
    );

    final result = Utf8TextLearningMaterialDecoder().decode(
      file,
      LearningMaterialKind.markdown,
    );

    expect(result.text, 'title\n\nbody');
    expect(result.kind, LearningMaterialKind.markdown);
    expect(result.sha256, hasLength(64));
  });

  test('text decoder rejects invalid UTF-8', () {
    final file = PickedDeviceFile(
      fileName: 'bad.txt',
      bytes: Uint8List.fromList([0xC3, 0x28]),
    );
    expect(
      () => Utf8TextLearningMaterialDecoder().decode(
        file,
        LearningMaterialKind.txt,
      ),
      throwsA(
        isA<LearningGenerationException>().having(
          (error) => error.kind,
          'kind',
          LearningGenerationFailureKind.unsupportedEncoding,
        ),
      ),
    );
  });
}
