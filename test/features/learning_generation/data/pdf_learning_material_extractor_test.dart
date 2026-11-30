import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:first_sentence_mobile/core/io/device_file_gateway.dart';
import 'package:first_sentence_mobile/features/learning_generation/data/learning_material_reader.dart';
import 'package:first_sentence_mobile/features/learning_generation/data/pdf_learning_material_extractor.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_generation_errors.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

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

  test('PDFBox extractor reads text from a one-page PDF', () async {
    final bytes = File('test/fixtures/learning_generation/text-material.pdf')
        .readAsBytesSync();
    final result = await FlutterPdfTextLearningMaterialExtractor().extract(
      PickedDeviceFile(fileName: 'text-material.pdf', bytes: bytes),
    );
    expect(result.pageCount, 1);
    expect(result.text, contains('learning'));
  }, skip: !Platform.isAndroid);

  test(
    'PDF extraction stops before reading pages past the text limit',
    () async {
      const channel = MethodChannel('pdf_text');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final requestedPages = <int>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        switch (call.method) {
          case 'initDoc':
            return <String, Object?>{'length': 3, 'info': <String, Object?>{}};
          case 'getDocPageText':
            final arguments = call.arguments as Map<Object?, Object?>;
            final number = arguments['number']! as int;
            requestedPages.add(number);
            return List.filled(600000, number == 1 ? 'a' : 'b').join();
          default:
            throw UnsupportedError(call.method);
        }
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      final reader = DefaultLearningMaterialReader(
        pdfExtractor: FlutterPdfTextLearningMaterialExtractor(),
      );
      final bytes = Uint8List.fromList(latin1.encode('%PDF-1.7\n%%EOF\n'));

      await expectLater(
        reader.read(PickedDeviceFile(fileName: 'large.pdf', bytes: bytes)),
        throwsA(
          isA<LearningGenerationException>().having(
            (error) => error.kind,
            'kind',
            LearningGenerationFailureKind.textTooLong,
          ),
        ),
      );
      expect(requestedPages, [1, 2]);
    },
  );

  test('native page text limit maps to a safe text-too-long failure', () async {
    const channel = MethodChannel('pdf_text');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      throw PlatformException(code: 'TEXT_TOO_LONG');
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    await expectLater(
      MethodChannelPdfTextPlatform().readPage('/tmp/large.pdf', 1),
      throwsA(
        isA<LearningGenerationException>().having(
          (error) => error.kind,
          'kind',
          LearningGenerationFailureKind.textTooLong,
        ),
      ),
    );
  });
}
