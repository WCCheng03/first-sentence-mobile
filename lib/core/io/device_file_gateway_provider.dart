import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'device_file_gateway.dart';
import 'learning_content_file_gateway.dart';

final deviceFileGatewayProvider = Provider<DeviceFileGateway>(
  (ref) => PluginDeviceFileGateway(),
);

final transferFilePickerProvider = Provider<TransferFilePicker>((ref) {
  final gateway = ref.watch(deviceFileGatewayProvider);
  if (gateway is TransferFilePicker) return gateway as TransferFilePicker;
  return GatewayBackedTransferFilePicker(gateway);
});

final learningContentFileGatewayProvider = Provider<LearningContentFileGateway>(
  (ref) => PluginLearningContentFileGateway(),
);
