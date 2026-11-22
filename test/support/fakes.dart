import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:first_sentence_mobile/core/io/device_file_gateway.dart';
import 'package:first_sentence_mobile/core/io/learning_content_file_gateway.dart';

/// A [HttpClientAdapter] that answers from a callback instead of the network.
class FakeAdapter implements HttpClientAdapter {
  FakeAdapter(this.handler);

  final Future<ResponseBody> Function(RequestOptions options) handler;
  final List<RequestOptions> requests = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    requests.add(options);
    return handler(options);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody jsonBody(Object? body, int statusCode) => ResponseBody.fromString(
  jsonEncode(body),
  statusCode,
  headers: {
    Headers.contentTypeHeader: [Headers.jsonContentType],
  },
);

Dio testDio(FakeAdapter adapter) {
  final dio = Dio(BaseOptions(baseUrl: 'http://test.local/api/v2/mobile'));
  dio.httpClientAdapter = adapter;
  return dio;
}

/// A deterministic device file gateway for end-to-end transfer flows.
///
/// Results are consumed in order; an exhausted queue models a cancelled picker.
final class QueueDeviceFileGateway implements DeviceFileGateway {
  QueueDeviceFileGateway({
    List<PickedDeviceFile?> jsonFiles = const [],
    List<PickedDeviceFile?> audioFiles = const [],
  }) : jsonFiles = [...jsonFiles],
       audioFiles = [...audioFiles];

  final List<PickedDeviceFile?> jsonFiles;
  final List<PickedDeviceFile?> audioFiles;
  int pickJsonCalls = 0;
  int pickAudioCalls = 0;
  int shareCalls = 0;
  String? sharedName;
  Uint8List? sharedBytes;

  @override
  Future<PickedDeviceFile?> pickAudioFile() async {
    pickAudioCalls++;
    if (audioFiles.isEmpty) {
      return null;
    }
    return audioFiles.removeAt(0);
  }

  @override
  Future<PickedDeviceFile?> pickJsonFile() async {
    pickJsonCalls++;
    if (jsonFiles.isEmpty) {
      return null;
    }
    return jsonFiles.removeAt(0);
  }

  @override
  Future<void> shareFile({
    required String fileName,
    required Uint8List bytes,
  }) async {
    shareCalls++;
    sharedName = fileName;
    sharedBytes = bytes;
  }
}

/// A queue-backed learning-material picker for widget and controller fakes.
final class QueueLearningContentFileGateway
    implements LearningContentFileGateway {
  QueueLearningContentFileGateway({List<PickedDeviceFile?> files = const []})
    : files = [...files];

  final List<PickedDeviceFile?> files;
  int pickCalls = 0;

  @override
  Future<PickedDeviceFile?> pickLearningContentFile() async {
    pickCalls++;
    if (files.isEmpty) {
      return null;
    }
    return files.removeAt(0);
  }
}
