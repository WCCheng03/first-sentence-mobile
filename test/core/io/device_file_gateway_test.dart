import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/io/device_file_gateway.dart';

import '../../support/fake_platform_file.dart';

void main() {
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
}
