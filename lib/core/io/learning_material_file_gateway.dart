import 'package:file_picker/file_picker.dart';

import 'device_file_gateway.dart';
import 'transfer_file_limits.dart';

/// File selection boundary for learning-material generation.
abstract interface class LearningMaterialFileGateway {
  Future<PickedDeviceFile?> pickLearningMaterialFile();
}

/// Plugin-backed learning-material file picker.
class PluginLearningMaterialFileGateway implements LearningMaterialFileGateway {
  @override
  Future<PickedDeviceFile?> pickLearningMaterialFile() async {
    final file = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: const ['pdf', 'txt', 'md'],
    );
    if (file == null) {
      return null;
    }
    return readPickedDeviceFileWithinLimit(
      file,
      maxBytes: maxLearningMaterialFileBytes,
    );
  }
}
