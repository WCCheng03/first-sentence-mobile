import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/local_ai/application/voice_input_controller.dart';
import 'package:first_sentence_mobile/features/local_ai/presentation/widgets/asr_recipient_consent_dialog.dart';

void main() {
  testWidgets('consent dialog shows the actual receiver and supports decline', (
    tester,
  ) async {
    bool? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            return TextButton(
              onPressed: () async {
                result = await showAsrRecipientConsentDialog(
                  context,
                  const VoiceInputState(
                    status: VoiceInputStatus.awaitingConsent,
                    recipientProvider: 'OpenAI 兼容转写',
                    recipientAddress:
                        'https://speech.example.com/v1/audio/transcriptions',
                  ),
                );
              },
              child: const Text('open'),
            );
          },
        ),
      ),
    );

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.textContaining('OpenAI 兼容转写'), findsOneWidget);
    expect(find.textContaining('speech.example.com'), findsOneWidget);
    await tester.tap(find.byKey(const Key('asr-recipient-decline')));
    await tester.pumpAndSettle();
    expect(result, isFalse);
  });
}
