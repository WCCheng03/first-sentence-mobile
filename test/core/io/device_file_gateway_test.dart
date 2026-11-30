import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/io/device_file_gateway.dart';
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

  test('android transfer picker uses any file type', () async {
    FileType? pickedType;
    List<String>? pickedExtensions;
    final gateway = PluginDeviceFileGateway(
      platform: TargetPlatform.android,
      picker: ({required type, allowedExtensions}) async {
        pickedType = type;
        pickedExtensions = allowedExtensions;
        return FakePlatformFile(name: 'langrage.sqlite', size: 16);
      },
    );

    final picked = await gateway.pickTransferFile();

    expect(picked!.fileName, 'langrage.sqlite');
    expect(pickedType, FileType.any);
    expect(pickedExtensions, isNull);
  });

  test('ios transfer picker uses any file type', () async {
    FileType? pickedType;
    List<String>? pickedExtensions;
    final gateway = PluginDeviceFileGateway(
      platform: TargetPlatform.iOS,
      picker: ({required type, allowedExtensions}) async {
        pickedType = type;
        pickedExtensions = allowedExtensions;
        return FakePlatformFile(name: 'langrage.db', size: 16);
      },
    );

    await gateway.pickTransferFile();

    expect(pickedType, FileType.any);
    expect(pickedExtensions, isNull);
  });

  test('windows transfer picker keeps transfer extension filtering', () async {
    FileType? pickedType;
    List<String>? pickedExtensions;
    final gateway = PluginDeviceFileGateway(
      platform: TargetPlatform.windows,
      picker: ({required type, allowedExtensions}) async {
        pickedType = type;
        pickedExtensions = allowedExtensions;
        return FakePlatformFile(name: 'langrage.sqlite', size: 16);
      },
    );

    await gateway.pickTransferFile();

    expect(pickedType, FileType.custom);
    expect(pickedExtensions, ['json', 'sqlite', 'db']);
  });

  test('rejects an oversized voice sample before reading its bytes', () async {
    final file = FakePlatformFile(
      name: 'large.wav',
      size: 8 * 1024 * 1024 + 1,
      bytes: const [1],
    );
    FilePickerPlatform.instance = _FakeFilePickerPlatform(file);
    final gateway = PluginDeviceFileGateway(platform: TargetPlatform.android);

    await expectLater(
      gateway.pickAudioFile(),
      throwsA(isA<TransferFileTooLargeException>()),
    );
    expect(file.readAsBytesCalls, 0);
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
