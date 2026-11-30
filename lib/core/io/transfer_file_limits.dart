/// Shared limits for user-picked transfer files.
const int maxJsonTransferFileBytes = 100 * 1024 * 1024;
const int maxSnapshotTransferFileBytes = 256 * 1024 * 1024;
const int maxTransferFileBytes = maxSnapshotTransferFileBytes;
const int maxLearningMaterialFileBytes = 25 * 1024 * 1024;
const int maxCloneAudioFileBytes = 8 * 1024 * 1024;

/// Thrown by file gateways before a picked transfer file is fully buffered.
class TransferFileTooLargeException implements Exception {
  const TransferFileTooLargeException({
    required this.fileName,
    required this.byteLength,
    required this.maxBytes,
  });

  final String fileName;
  final int byteLength;
  final int maxBytes;

  @override
  String toString() =>
      '文件 $fileName 超过导入上限（${byteLength > maxBytes ? byteLength : maxBytes} bytes）。';
}
