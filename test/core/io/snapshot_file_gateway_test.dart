import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/io/snapshot_file_gateway.dart';

import '../../support/fake_platform_file.dart';

void main() {
  test('android snapshot picker uses any file type', () async {
    FileType? pickedType;
    List<String>? pickedExtensions;
    final gateway = PluginSnapshotFileGateway(
      platform: TargetPlatform.android,
      picker: ({required type, allowedExtensions}) async {
        pickedType = type;
        pickedExtensions = allowedExtensions;
        return FakePlatformFile(name: 'langrage.sqlite', size: 16);
      },
    );

    final picked = await gateway.pickSqliteFile();

    expect(picked!.fileName, 'langrage.sqlite');
    expect(pickedType, FileType.any);
    expect(pickedExtensions, isNull);
  });

  test('ios snapshot picker uses any file type', () async {
    FileType? pickedType;
    List<String>? pickedExtensions;
    final gateway = PluginSnapshotFileGateway(
      platform: TargetPlatform.iOS,
      picker: ({required type, allowedExtensions}) async {
        pickedType = type;
        pickedExtensions = allowedExtensions;
        return FakePlatformFile(name: 'langrage.db', size: 16);
      },
    );

    await gateway.pickSqliteFile();

    expect(pickedType, FileType.any);
    expect(pickedExtensions, isNull);
  });

  test('windows snapshot picker keeps sqlite extension filtering', () async {
    FileType? pickedType;
    List<String>? pickedExtensions;
    final gateway = PluginSnapshotFileGateway(
      platform: TargetPlatform.windows,
      picker: ({required type, allowedExtensions}) async {
        pickedType = type;
        pickedExtensions = allowedExtensions;
        return FakePlatformFile(name: 'langrage.sqlite', size: 16);
      },
    );

    await gateway.pickSqliteFile();

    expect(pickedType, FileType.custom);
    expect(pickedExtensions, ['sqlite', 'db']);
  });
}
