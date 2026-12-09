import 'package:flutter/material.dart';

import '../../application/voice_input_controller.dart';

Future<bool> showAsrRecipientConsentDialog(
  BuildContext context,
  VoiceInputState state,
) async {
  final result = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (dialogContext) {
      return AlertDialog(
        key: const Key('asr-recipient-consent-dialog'),
        title: const Text('确认音频接收方'),
        content: Text(
          '这段录音将发送给以下语音识别服务：\n\n'
          '${state.recipientProvider ?? '当前语音识别服务'}\n'
          '${state.recipientAddress ?? ''}\n\n'
          '同一地址只需确认一次；更换协议、主机、端口或接口路径后会再次确认。',
        ),
        actions: [
          TextButton(
            key: const Key('asr-recipient-decline'),
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消上传'),
          ),
          FilledButton(
            key: const Key('asr-recipient-confirm'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('确认并上传'),
          ),
        ],
      );
    },
  );
  return result ?? false;
}
