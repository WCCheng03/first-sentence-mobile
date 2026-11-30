import 'package:file_picker/file_picker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/io/learning_material_file_gateway.dart';
import 'package:first_sentence_mobile/core/io/transfer_file_limits.dart';

import '../../support/fake_platform_file.dart';

void main() {
  late FilePickerPlatform originalPicker;

  setUp(() {
    originalPicker = FilePickerPlatform.instance;
  });

  tearDown(() {
    FilePickerPlatform.instance = originalPicker;
  });

  test(
    'rejects an oversized learning material before reading its bytes',
    () async {
      final file = FakePlatformFile(
        name: 'large.pdf',
        size: 25 * 1024 * 1024 + 1,
        bytes: const [1],
      );
      FilePickerPlatform.instance = _FakeFilePickerPlatform(file);

      await expectLater(
        PluginLearningMaterialFileGateway().pickLearningMaterialFile(),
        throwsA(isA<TransferFileTooLargeException>()),
      );
      expect(file.readAsBytesCalls, 0);
    },
  );

  test('reads a learning material within the size limit', () async {
    final file = FakePlatformFile(
      name: 'notes.pdf',
      size: 3,
      bytes: const [1, 2, 3],
    );
    FilePickerPlatform.instance = _FakeFilePickerPlatform(file);

    final picked = await PluginLearningMaterialFileGateway()
        .pickLearningMaterialFile();

    expect(picked?.fileName, 'notes.pdf');
    expect(picked?.bytes, const [1, 2, 3]);
    expect(file.readAsBytesCalls, 1);
  });
}

final class _FakeFilePickerPlatform extends FilePickerPlatform {
  _FakeFilePickerPlatform(this.file);

  final PlatformFile? file;

  @override
  Future<PlatformFile?> pickFile({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    return file;
  }
}
