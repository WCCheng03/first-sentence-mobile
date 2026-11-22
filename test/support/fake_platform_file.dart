import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';

final class FakePlatformFile extends PlatformFile {
  FakePlatformFile({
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
  String? get path => null;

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
