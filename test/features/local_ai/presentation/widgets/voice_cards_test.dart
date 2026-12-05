import 'package:first_sentence_mobile/core/theme.dart';
import 'package:first_sentence_mobile/features/local_ai/presentation/widgets/voice_cards.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _host(Widget child) {
  return MaterialApp(
    theme: buildAppTheme(),
    home: Scaffold(body: child),
  );
}

Widget _managementHost(List<VoiceMenuAction> actions) {
  return _host(
    VoiceManagementCard(
      title: '低沉旁白',
      sourceLabel: '声音克隆',
      summary: '语速自然 · 情绪克制',
      statusLabel: '默认',
      icon: Icons.mic_none_outlined,
      busy: false,
      previewState: VoicePreviewVisualState.idle,
      onPreview: () {},
      onEdit: () {},
      menuActions: actions,
    ),
  );
}

void main() {
  testWidgets('option card keeps selection and preview independent', (
    tester,
  ) async {
    var selected = 0;
    var previewed = 0;

    await tester.pumpWidget(
      _host(
        RadioGroup<String>(
          groupValue: 'a',
          onChanged: (_) {},
          child: VoiceOptionCard<String>(
            value: 'a',
            title: '声音 A',
            sourceLabel: '预设音色',
            icon: Icons.record_voice_over_outlined,
            selected: true,
            onTap: () => selected++,
            previewState: VoicePreviewVisualState.idle,
            onPreview: () => previewed++,
            previewKey: const Key('voice-preview'),
          ),
        ),
      ),
    );

    await tester.tap(find.text('声音 A'));
    await tester.tap(find.byKey(const Key('voice-preview')));

    expect(selected, 1);
    expect(previewed, 1);
    expect(tester.widget<Radio<String>>(find.byType(Radio<String>)).value, 'a');
  });

  testWidgets('management card hides empty menu and exposes menu actions', (
    tester,
  ) async {
    await tester.pumpWidget(_managementHost(const []));
    expect(find.byTooltip('更多'), findsNothing);

    await tester.pumpWidget(
      _managementHost([
        VoiceMenuAction(
          id: 'default',
          label: '设为默认',
          icon: Icons.star_border,
          onSelected: () {},
        ),
      ]),
    );

    expect(find.byTooltip('更多'), findsOneWidget);
    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    expect(find.text('设为默认'), findsOneWidget);
  });
}
