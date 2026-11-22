import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/io/device_file_gateway.dart';
import 'package:first_sentence_mobile/features/learning_generation/data/pdf_learning_material_extractor.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_generation_errors.dart';

void main() {
  group('pdfBytesContainEncryptionDictionary', () {
    test('detects an indirect encryption dictionary reference', () {
      final bytes = Uint8List.fromList(
        latin1.encode(
          '%PDF-1.7\n'
          '5 0 obj\n'
          '<< /Filter /Standard /V 2 /R 3 >>\n'
          'endobj\n'
          'trailer\n'
          '<< /Size 6 /Root 1 0 R /Encrypt 5 0 R >>\n'
          '%%EOF\n',
        ),
      );

      expect(pdfBytesContainEncryptionDictionary(bytes), isTrue);
    });

    test('detects an inline encryption dictionary', () {
      final bytes = Uint8List.fromList(
        latin1.encode(
          '%PDF-1.7\n'
          'trailer\n'
          '<< /Size 2 /Encrypt << /Filter /Standard >> >>\n'
          '%%EOF\n',
        ),
      );

      expect(pdfBytesContainEncryptionDictionary(bytes), isTrue);
    });

    test('returns false for a normal PDF', () {
      final bytes = File('test/fixtures/learning_generation/text-material.pdf')
          .readAsBytesSync();

      expect(pdfBytesContainEncryptionDictionary(bytes), isFalse);
    });

    test('does not treat ordinary /Encrypt text as a dictionary', () {
      final bytes = Uint8List.fromList(
        latin1.encode(
          '%PDF-1.7\n'
          '% The word /Encrypt appears here only as documentation.\n'
          '%%EOF\n',
        ),
      );

      expect(pdfBytesContainEncryptionDictionary(bytes), isFalse);
    });
  });

  test(
    'extractor rejects encrypted PDFs before invoking the PDF plugin',
    () async {
      final bytes = Uint8List.fromList(
        latin1.encode(
          '%PDF-1.7\n'
          '5 0 obj\n'
          '<< /Filter /Standard /V 2 /R 3 >>\n'
          'endobj\n'
          'trailer\n'
          '<< /Size 6 /Root 1 0 R /Encrypt 5 0 R >>\n'
          '%%EOF\n',
        ),
      );

      await expectLater(
        FlutterPdfTextLearningMaterialExtractor().extract(
          PickedDeviceFile(fileName: 'encrypted.pdf', bytes: bytes),
        ),
        throwsA(
          isA<LearningGenerationException>().having(
            (error) => error.kind,
            'kind',
            LearningGenerationFailureKind.encryptedPdf,
          ),
        ),
      );
    },
  );

  test('flutter_pdf_text extractor reads text from a one-page PDF', () async {
    final bytes = File('test/fixtures/learning_generation/text-material.pdf')
        .readAsBytesSync();
    final result = await FlutterPdfTextLearningMaterialExtractor().extract(
      PickedDeviceFile(fileName: 'text-material.pdf', bytes: bytes),
    );
    expect(result.pageCount, 1);
    expect(result.text, contains('learning'));
  }, skip: !Platform.isAndroid);
}
