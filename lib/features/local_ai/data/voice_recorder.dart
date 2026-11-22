import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';
import 'package:uuid/uuid.dart';

class RecordedVoice {
  const RecordedVoice({required this.bytes, required this.mimeType});

  final Uint8List bytes;
  final String mimeType;
}

class VoiceRecorderException implements Exception {
  const VoiceRecorderException(this.message);

  final String message;

  @override
  String toString() => 'VoiceRecorderException: $message';
}

abstract interface class VoiceRecorder {
  Future<bool> hasPermission();

  Future<void> start();

  Future<RecordedVoice?> stop();

  Future<void> cancel();

  Future<void> dispose();
}

class DeviceVoiceRecorder implements VoiceRecorder {
  DeviceVoiceRecorder({
    AudioRecorder? recorder,
    Future<Directory> Function()? temporaryDirectory,
    Uuid? uuid,
  }) : _recorder = recorder ?? AudioRecorder(),
       _temporaryDirectory = temporaryDirectory ?? getTemporaryDirectory,
       _uuid = uuid ?? Uuid();

  final AudioRecorder _recorder;
  final Future<Directory> Function() _temporaryDirectory;
  final Uuid _uuid;
  String? _path;
  bool _recording = false;

  @override
  Future<bool> hasPermission() => _recorder.hasPermission();

  @override
  Future<void> start() async {
    if (_recording) {
      return;
    }
    if (!await _recorder.isEncoderSupported(AudioEncoder.wav)) {
      throw const VoiceRecorderException('当前设备不支持 WAV 录音');
    }
    final directory = await _temporaryDirectory();
    await directory.create(recursive: true);
    final path = p.join(directory.path, 'langrage_asr_${_uuid.v4()}.wav');
    try {
      await _recorder.start(
        const RecordConfig(
          encoder: AudioEncoder.wav,
          bitRate: 256000,
          sampleRate: 16000,
          numChannels: 1,
          autoGain: true,
          echoCancel: true,
          noiseSuppress: true,
        ),
        path: path,
      );
      _path = path;
      _recording = true;
    } catch (_) {
      await _deletePath(path);
      rethrow;
    }
  }

  @override
  Future<RecordedVoice?> stop() async {
    if (!_recording) {
      return null;
    }
    _recording = false;
    final requestedPath = _path;
    _path = null;
    String? path;
    try {
      path = await _recorder.stop() ?? requestedPath;
      if (path == null) {
        return null;
      }
      final file = File(path);
      if (!await file.exists()) {
        return null;
      }
      final bytes = await file.readAsBytes();
      return RecordedVoice(bytes: bytes, mimeType: 'audio/wav');
    } finally {
      await _deletePath(path ?? requestedPath);
    }
  }

  @override
  Future<void> cancel() async {
    if (!_recording) {
      return;
    }
    _recording = false;
    final path = _path;
    _path = null;
    try {
      await _recorder.cancel();
    } finally {
      await _deletePath(path);
    }
  }

  @override
  Future<void> dispose() async {
    if (_recording) {
      try {
        await cancel();
      } catch (_) {
        // Disposal is best effort; the OS also clears temp files.
      }
    }
    await _recorder.dispose();
  }

  Future<void> _deletePath(String? path) async {
    if (path == null) {
      return;
    }
    try {
      final file = File(path);
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {
      // A locked temp file is harmless and will be cleared by the OS.
    }
  }
}
