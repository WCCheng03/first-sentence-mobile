import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/io/learning_content_file_gateway.dart';

void main() {
  test('oversized picked files are rejected before bytes are read', () async {
    final file = _FakePlatformFile(
      name: 'too-large.db',
      size: maxPickedLearningContentFileBytes + 1,
    );

    await expectLater(
      readPickedLearningContentFile(file),
      throwsA(isA<LearningContentFileTooLargeException>()),
    );
    expect(file.readAsBytesCalls, 0);
  });

  test('normal picked files expose their bytes', () async {
    final file = _FakePlatformFile(
      name: 'content.sqlite',
      size: 4,
      bytes: Uint8List.fromList([1, 2, 3, 4]),
    );

    final picked = await readPickedLearningContentFile(file);

    expect(picked.fileName, 'content.sqlite');
    expect(picked.bytes, [1, 2, 3, 4]);
    expect(file.readAsBytesCalls, 1);
  });
  test(
    'android picker uses any type so sqlite files remain selectable',
    () async {
      FileType? pickedType;
      List<String>? pickedExtensions;
      final file = _FakePlatformFile(
        name: 'dictionary.sqlite',
        size: 8,
        bytes: Uint8List.fromList([1, 2, 3, 4, 5, 6, 7, 8]),
      );
      final gateway = PluginLearningContentFileGateway(
        platform: TargetPlatform.android,
        picker: ({required type, allowedExtensions}) async {
          pickedType = type;
          pickedExtensions = allowedExtensions;
          return file;
        },
      );

      final picked = await gateway.pickLearningContentFile();

      expect(picked!.fileName, 'dictionary.sqlite');
      expect(pickedType, FileType.any);
      expect(pickedExtensions, isNull);
    },
  );

  test('ios picker uses any type so sqlite files remain selectable', () async {
    FileType? pickedType;
    List<String>? pickedExtensions;
    final file = _FakePlatformFile(
      name: 'dictionary.db',
      size: 4,
      bytes: [1, 2, 3, 4],
    );
    final gateway = PluginLearningContentFileGateway(
      platform: TargetPlatform.iOS,
      picker: ({required type, allowedExtensions}) async {
        pickedType = type;
        pickedExtensions = allowedExtensions;
        return file;
      },
    );

    await gateway.pickLearningContentFile();

    expect(pickedType, FileType.any);
    expect(pickedExtensions, isNull);
  });
  test('desktop picker keeps the custom extension filter', () async {
    FileType? pickedType;
    List<String>? pickedExtensions;
    final file = _FakePlatformFile(
      name: 'content.json',
      size: 2,
      bytes: [1, 2],
    );
    final gateway = PluginLearningContentFileGateway(
      platform: TargetPlatform.windows,
      picker: ({required type, allowedExtensions}) async {
        pickedType = type;
        pickedExtensions = allowedExtensions;
        return file;
      },
    );

    await gateway.pickLearningContentFile();

    expect(pickedType, FileType.custom);
    expect(pickedExtensions, ['json', 'db', 'sqlite']);
  });
}

final class _FakePlatformFile extends PlatformFile {
  _FakePlatformFile({
    required this.name,
    required this.size,
    this.bytes = const [],
  });

  @override
  final String name;

  final int size;
  final List<int> bytes;
  int readAsBytesCalls = 0;

  @override
  Uri get uri => Uri.file('/tmp/$name');

  @override
  Never get xFile => throw UnsupportedError('xFile is not used');

  @override
  int? lengthSync() => size;

  @override
  Future<int?> length() async => size;

  @override
  Future<Uint8List> readAsBytes() async {
    readAsBytesCalls++;
    return Uint8List.fromList(bytes);
  }

  @override
  Stream<Uint8List> readAsByteStream() =>
      Stream.value(Uint8List.fromList(bytes));
}
