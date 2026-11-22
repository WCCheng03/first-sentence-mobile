import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app_info.dart';
import '../io/device_file_gateway_provider.dart';
import 'diagnostics_providers.dart';

/// Opens the platform share sheet with a redacted support bundle.
Future<void> exportDiagnostics(BuildContext context, WidgetRef ref) async {
  final diagnostics = ref.read(appDiagnosticsProvider);
  final messenger = ScaffoldMessenger.of(context);
  try {
    await diagnostics.shareBundle(
      gateway: ref.read(deviceFileGatewayProvider),
      appVersion: appVersion,
    );
    if (!context.mounted) {
      return;
    }
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(const SnackBar(content: Text('诊断信息已生成')));
  } catch (error, stack) {
    diagnostics.record(error, stack, source: 'diagnostics-export');
    if (!context.mounted) {
      return;
    }
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(const SnackBar(content: Text('无法导出诊断信息，请稍后重试')));
  }
}
