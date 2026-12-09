import 'package:flutter/material.dart';

import '../../../../core/ai/cloud_engine_config.dart';

Future<bool> confirmLegacyLlmBinding(
  BuildContext context,
  CloudEngineSnapshot snapshot,
) async {
  final result = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text('使用当前文本模型继续？'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('旧会话没有保存模型。继续时会把内容发送给：'),
          const SizedBox(height: 12),
          Text(
            snapshot.displayName,
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 4),
          Text(snapshot.endpoint.uri.toString()),
          const SizedBox(height: 4),
          Text('模型：${snapshot.modelName}'),
          const SizedBox(height: 12),
          const Text('确认后，本次选择会固定到该会话，后续继续使用同一目标。'),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(false),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const Key('legacy-llm-confirm'),
          onPressed: () => Navigator.of(dialogContext).pop(true),
          child: const Text('使用当前模型'),
        ),
      ],
    ),
  );
  return result ?? false;
}
