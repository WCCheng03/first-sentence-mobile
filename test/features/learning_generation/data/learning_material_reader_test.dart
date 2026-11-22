import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/io/device_file_gateway.dart';
import 'package:first_sentence_mobile/features/learning_generation/data/learning_material_reader.dart';
import 'package:first_sentence_mobile/features/learning_generation/data/pdf_learning_material_extractor.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_generation_errors.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_material_limits.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_material_models.dart';

void main() {
  test(
    'reader rejects a PDF below the text threshold before generation',
    () async {
      final reader = DefaultLearningMaterialReader(
        pdfExtractor: _FakePdfExtractor(
          ExtractedLearningMaterial(
            kind: LearningMaterialKind.pdf,
            fileName: 'scan.pdf',
            text: '1\n2\n3',
            sha256: List.filled(64, 'a').join(),
            pageCount: 20,
            textBearingPageCount: 0,
          ),
        ),
      );
      await expectLater(
        reader.read(
          PickedDeviceFile(fileName: 'scan.pdf', bytes: Uint8List(1)),
        ),
        throwsA(
          isA<LearningGenerationException>().having(
            (error) => error.kind,
            'kind',
            LearningGenerationFailureKind.noExtractableText,
          ),
        ),
      );
    },
  );

  test('reader extracts a text PDF and records page count', () async {
    final reader = DefaultLearningMaterialReader(
      pdfExtractor: _FakePdfExtractor(
        ExtractedLearningMaterial(
          kind: LearningMaterialKind.pdf,
          fileName: 'text-material.pdf',
          text: List.filled(30, 'learning ').join(),
          sha256: List.filled(64, 'a').join(),
          pageCount: 1,
          textBearingPageCount: 1,
        ),
      ),
    );
    final result = await reader.read(
      PickedDeviceFile(fileName: 'text-material.pdf', bytes: Uint8List(1)),
    );
    expect(result.kind, LearningMaterialKind.pdf);
    expect(result.pageCount, 1);
    expect(result.text, contains('learning'));
    expect(result.sha256, hasLength(64));
  });

  test('reader rejects empty text material', () async {
    final reader = DefaultLearningMaterialReader();
    await expectLater(
      reader.read(PickedDeviceFile(fileName: 'empty.txt', bytes: Uint8List(0))),
      throwsA(
        isA<LearningGenerationException>().having(
          (error) => error.kind,
          'kind',
          LearningGenerationFailureKind.noExtractableText,
        ),
      ),
    );
  });

  test('reader rejects unsupported extension and oversize files', () async {
    final reader = DefaultLearningMaterialReader();
    await expectLater(
      reader.read(
        PickedDeviceFile(fileName: 'notes.docx', bytes: Uint8List(1)),
      ),
      throwsA(
        isA<LearningGenerationException>().having(
          (error) => error.kind,
          'kind',
          LearningGenerationFailureKind.unsupportedFile,
        ),
      ),
    );
    await expectLater(
      reader.read(
        PickedDeviceFile(
          fileName: 'big.txt',
          bytes: Uint8List(maxLearningMaterialBytes + 1),
        ),
      ),
      throwsA(
        isA<LearningGenerationException>().having(
          (error) => error.kind,
          'kind',
          LearningGenerationFailureKind.fileTooLarge,
        ),
      ),
    );
  });

  test('reader applies the exact PDF page and text thresholds', () async {
    final cases = <_ThresholdCase>[
      _ThresholdCase(
        name: 'single page needs 40 non-whitespace characters',
        text: 'short text',
        pageCount: 1,
        textBearingPageCount: 1,
      ),
      _ThresholdCase(
        name: 'multi-page needs 30 percent text-bearing pages',
        text: List.filled(10, 'enough total non-whitespace characters ').join(),
        pageCount: 10,
        textBearingPageCount: 2,
      ),
      _ThresholdCase(
        name: 'total text needs 200 non-whitespace characters',
        text: 'short text',
        pageCount: 2,
        textBearingPageCount: 2,
      ),
    ];

    for (final testCase in cases) {
      final reader = DefaultLearningMaterialReader(
        pdfExtractor: _FakePdfExtractor(
          ExtractedLearningMaterial(
            kind: LearningMaterialKind.pdf,
            fileName: 'scan.pdf',
            text: testCase.text,
            sha256: List.filled(64, 'a').join(),
            pageCount: testCase.pageCount,
            textBearingPageCount: testCase.textBearingPageCount,
          ),
        ),
      );

      await expectLater(
        reader.read(
          PickedDeviceFile(fileName: 'scan.pdf', bytes: Uint8List(1)),
        ),
        throwsA(
          isA<LearningGenerationException>().having(
            (error) => error.kind,
            'kind',
            LearningGenerationFailureKind.noExtractableText,
          ),
        ),
        reason: testCase.name,
      );
    }
  });

  test(
    'reader rejects PDFs above 500 pages and text above one million chars',
    () async {
      final tooManyPages = DefaultLearningMaterialReader(
        pdfExtractor: _FakePdfExtractor(
          ExtractedLearningMaterial(
            kind: LearningMaterialKind.pdf,
            fileName: 'long.pdf',
            text: List.filled(30, 'learning ').join(),
            sha256: List.filled(64, 'a').join(),
            pageCount: maxLearningMaterialPdfPages + 1,
            textBearingPageCount: 200,
          ),
        ),
      );
      await expectLater(
        tooManyPages.read(
          PickedDeviceFile(fileName: 'long.pdf', bytes: Uint8List(1)),
        ),
        throwsA(
          isA<LearningGenerationException>().having(
            (error) => error.kind,
            'kind',
            LearningGenerationFailureKind.textTooLong,
          ),
        ),
      );

      final tooLongText = DefaultLearningMaterialReader();
      await expectLater(
        tooLongText.read(
          PickedDeviceFile(
            fileName: 'long.txt',
            bytes: Uint8List.fromList(
              List.filled(maxLearningMaterialCharacters + 1, 97),
            ),
          ),
        ),
        throwsA(
          isA<LearningGenerationException>().having(
            (error) => error.kind,
            'kind',
            LearningGenerationFailureKind.textTooLong,
          ),
        ),
      );
    },
  );
}

final class _FakePdfExtractor implements PdfLearningMaterialExtractor {
  const _FakePdfExtractor(this.result);

  final ExtractedLearningMaterial result;

  @override
  Future<ExtractedLearningMaterial> extract(PickedDeviceFile file) async {
    return result;
  }
}

final class _ThresholdCase {
  _ThresholdCase({
    required this.name,
    required this.text,
    required this.pageCount,
    required this.textBearingPageCount,
  });

  final String name;
  final String text;
  final int pageCount;
  final int textBearingPageCount;
}
