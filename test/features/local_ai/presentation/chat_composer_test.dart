import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/theme.dart';
import 'package:first_sentence_mobile/features/local_ai/application/voice_input_controller.dart';
import 'package:first_sentence_mobile/features/local_ai/presentation/widgets/chat_composer.dart';

const _modeToggle = Key('chat-mode-toggle');
const _textInput = Key('chat-text-input');
const _send = Key('chat-send');
const _holdToTalk = Key('hold-to-talk');
const _recordingOverlay = Key('recording-overlay');
const _voiceZone = Key('recording-voice-zone');
const _textZone = Key('recording-text-zone');

final class _ComposerHarness {
  final sentTexts = <String>[];
  final deliveries = <VoiceInputDelivery>[];
  int startCalls = 0;
  int cancelCalls = 0;
}

Future<(TextEditingController, FocusNode)> _pumpComposer(
  WidgetTester tester, {
  required _ComposerHarness harness,
  bool enabled = true,
  bool busy = false,
  bool recording = false,
  String initialText = '',
  ChatComposerMode initialMode = ChatComposerMode.text,
  Brightness brightness = Brightness.light,
}) async {
  final controller = TextEditingController(text: initialText);
  final focusNode = FocusNode();
  addTearDown(controller.dispose);
  addTearDown(focusNode.dispose);

  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(brightness),
      home: Scaffold(
        body: Column(
          children: [
            const Spacer(),
            ChatComposer(
              textController: controller,
              focusNode: focusNode,
              enabled: enabled,
              busy: busy,
              recording: recording,
              hintText: '输入消息…',
              onSend: harness.sentTexts.add,
              onStartRecording: () => harness.startCalls++,
              onFinishRecording: harness.deliveries.add,
              onCancelRecording: () => harness.cancelCalls++,
              initialMode: initialMode,
            ),
          ],
        ),
      ),
    ),
  );
  await tester.pump();
  return (controller, focusNode);
}

void main() {
  late _ComposerHarness harness;

  setUp(() {
    harness = _ComposerHarness();
  });

  testWidgets('default text mode shows input, send and voice toggle', (
    tester,
  ) async {
    await _pumpComposer(tester, harness: harness);

    expect(find.byKey(_textInput), findsOneWidget);
    expect(find.byKey(_send), findsOneWidget);
    expect(find.byKey(_modeToggle), findsOneWidget);
    expect(find.byKey(_holdToTalk), findsNothing);
    expect(find.byKey(_recordingOverlay), findsNothing);
  });

  testWidgets(
    'toggling switches to the full-width hold button and hides the input',
    (tester) async {
      await _pumpComposer(tester, harness: harness);

      await tester.tap(find.byKey(_modeToggle));
      await tester.pump();

      expect(find.byKey(_textInput), findsNothing);
      expect(find.byKey(_send), findsNothing);
      expect(find.byKey(_holdToTalk), findsOneWidget);
    },
  );

  testWidgets('switching to voice mode dismisses the keyboard', (tester) async {
    final (controller, focusNode) = await _pumpComposer(
      tester,
      harness: harness,
    );

    await tester.enterText(find.byKey(_textInput), 'draft');
    await tester.pump();
    expect(controller.text, 'draft');
    expect(focusNode.hasFocus, isTrue);

    await tester.tap(find.byKey(_modeToggle));
    await tester.pump();

    expect(focusNode.hasFocus, isFalse);
  });

  testWidgets('unsent draft survives a voice-mode round trip', (tester) async {
    await _pumpComposer(tester, harness: harness, initialText: 'Hello draft');

    await tester.tap(find.byKey(_modeToggle));
    await tester.pump();
    expect(find.byKey(_textInput), findsNothing);

    await tester.tap(find.byKey(_modeToggle));
    await tester.pump();

    expect(find.byKey(_textInput), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byKey(_textInput)).controller!.text,
      'Hello draft',
    );
  });

  testWidgets('send forwards the trimmed text once', (tester) async {
    final (controller, _) = await _pumpComposer(
      tester,
      harness: harness,
      initialText: '  hi  ',
    );

    await tester.tap(find.byKey(_send));
    await tester.pump();

    expect(harness.sentTexts, ['hi']);
    expect(controller.text, '  hi  ');
  });

  testWidgets('dragging left to the cancel zone cancels without ASR', (
    tester,
  ) async {
    await _pumpComposer(
      tester,
      harness: harness,
      recording: true,
      initialMode: ChatComposerMode.voice,
    );
    await tester.pump();

    final gesture = await tester.startGesture(
      tester.getCenter(find.byKey(_holdToTalk)),
    );
    await tester.pump();
    expect(find.byKey(_recordingOverlay), findsOneWidget);
    expect(find.text('松开 发送'), findsOneWidget);

    await gesture.moveTo(
      tester.getCenter(
        find.descendant(
          of: find.byKey(_recordingOverlay),
          matching: find.bySemanticsLabel('松开取消'),
        ),
      ),
    );
    await tester.pump();
    expect(find.textContaining('取消'), findsWidgets);

    await gesture.up();
    await tester.pump();

    expect(harness.cancelCalls, 1);
    expect(harness.deliveries, isEmpty);
    expect(harness.startCalls, 1);
  });

  testWidgets('dragging right to the text zone finishes with text delivery', (
    tester,
  ) async {
    await _pumpComposer(
      tester,
      harness: harness,
      recording: true,
      initialMode: ChatComposerMode.voice,
    );

    final gesture = await tester.startGesture(
      tester.getCenter(find.byKey(_holdToTalk)),
    );
    await tester.pump();

    await gesture.moveTo(tester.getCenter(find.byKey(_textZone)));
    await tester.pump();
    expect(find.textContaining('转文字'), findsWidgets);

    await gesture.up();
    await tester.pump();

    expect(harness.deliveries, [VoiceInputDelivery.text]);
    expect(harness.cancelCalls, 0);
  });

  testWidgets('releasing the center zone finishes with voice delivery', (
    tester,
  ) async {
    await _pumpComposer(
      tester,
      harness: harness,
      recording: true,
      initialMode: ChatComposerMode.voice,
    );

    final gesture = await tester.startGesture(
      tester.getCenter(find.byKey(_holdToTalk)),
    );
    await tester.pump();

    await gesture.moveTo(tester.getCenter(find.byKey(_voiceZone)));
    await tester.pump();

    await gesture.up();
    await tester.pump();

    expect(harness.deliveries, [VoiceInputDelivery.voice]);
    expect(harness.cancelCalls, 0);
  });

  testWidgets('releasing outside the marked zones defaults to voice delivery', (
    tester,
  ) async {
    await _pumpComposer(
      tester,
      harness: harness,
      recording: true,
      initialMode: ChatComposerMode.voice,
    );

    final gesture = await tester.startGesture(
      tester.getCenter(find.byKey(_holdToTalk)),
    );
    await tester.pump();

    // Move to the free space above the zone row (no explicit zone).
    await gesture.moveTo(const Offset(400, 80));
    await tester.pump();

    await gesture.up();
    await tester.pump();

    expect(harness.deliveries, [VoiceInputDelivery.voice]);
    expect(harness.cancelCalls, 0);
  });

  testWidgets('overlay highlights the hovered zone while dragging', (
    tester,
  ) async {
    await _pumpComposer(
      tester,
      harness: harness,
      recording: true,
      initialMode: ChatComposerMode.voice,
    );

    final gesture = await tester.startGesture(
      tester.getCenter(find.byKey(_holdToTalk)),
    );
    await tester.pump();

    final idleContainer = find
        .descendant(
          of: find.bySemanticsLabel('松开取消'),
          matching: find.byType(Container),
        )
        .first;
    final idlePanel =
        tester.widget<Container>(idleContainer).decoration as BoxDecoration;
    final idleColor = idlePanel.color;

    await gesture.moveTo(tester.getCenter(find.bySemanticsLabel('松开取消')));
    await tester.pump();

    final highlightedContainer = find
        .descendant(
          of: find.bySemanticsLabel('松开取消'),
          matching: find.byType(Container),
        )
        .first;
    final highlighted =
        tester.widget<Container>(highlightedContainer).decoration
            as BoxDecoration;
    expect(highlighted.color, isNotNull);
    expect(highlighted.color, isNot(idleColor));

    await gesture.up();
    await tester.pump();
  });

  testWidgets('overlay stays hidden until the parent reports recording', (
    tester,
  ) async {
    await _pumpComposer(
      tester,
      harness: harness,
      initialMode: ChatComposerMode.voice,
    );

    final gesture = await tester.startGesture(
      tester.getCenter(find.byKey(_holdToTalk)),
    );
    await tester.pump();

    // Permission-request phase: no overlay, no zones.
    expect(harness.startCalls, 1);
    expect(find.byKey(_recordingOverlay), findsNothing);

    await gesture.up();
    await tester.pump();

    // The release is still safe, non-sticky and delivers exactly once.
    expect(harness.deliveries, [VoiceInputDelivery.voice]);
    expect(harness.cancelCalls, 0);
    expect(find.byKey(_recordingOverlay), findsNothing);
  });

  testWidgets('down-up within one frame still finishes exactly once and '
      'closes the overlay', (tester) async {
    await _pumpComposer(
      tester,
      harness: harness,
      recording: true,
      initialMode: ChatComposerMode.voice,
    );

    final gesture = await tester.startGesture(
      tester.getCenter(find.byKey(_holdToTalk)),
    );
    // Deliberately no pump between down and up: the move/up/cancel handlers
    // must already be registered when the gesture starts.
    await gesture.up();
    await tester.pump();

    expect(harness.deliveries, [VoiceInputDelivery.voice]);
    expect(harness.cancelCalls, 0);
    expect(find.byKey(_recordingOverlay), findsNothing);

    // _pressing was reset: a normal follow-up press opens the overlay again
    // and delivers its own result.
    final second = await tester.startGesture(
      tester.getCenter(find.byKey(_holdToTalk)),
    );
    await tester.pump();
    expect(find.byKey(_recordingOverlay), findsOneWidget);
    await second.up();
    await tester.pump();

    expect(harness.deliveries, [
      VoiceInputDelivery.voice,
      VoiceInputDelivery.voice,
    ]);
    expect(find.byKey(_recordingOverlay), findsNothing);
  });

  testWidgets('voice mode stays selected after a finished delivery', (
    tester,
  ) async {
    await _pumpComposer(
      tester,
      harness: harness,
      recording: true,
      initialMode: ChatComposerMode.voice,
    );

    final gesture = await tester.startGesture(
      tester.getCenter(find.byKey(_holdToTalk)),
    );
    await tester.pump();
    await gesture.up();
    await tester.pump();

    expect(find.byKey(_holdToTalk), findsOneWidget);
    expect(find.byKey(_textInput), findsNothing);
  });

  testWidgets('hold-to-talk exposes action and recording semantics', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await _pumpComposer(
      tester,
      harness: harness,
      recording: false,
      initialMode: ChatComposerMode.voice,
    );

    final hold = tester.getSemantics(
      find.byKey(const Key('hold-to-talk-semantics')),
    );
    expect(hold.flagsCollection.isButton, isTrue);
    expect(hold.flagsCollection.isEnabled.name, 'isTrue');
    expect(hold.label, '按住说话');
    expect(hold.hint, contains('取消'));

    await _pumpComposer(
      tester,
      harness: harness,
      recording: true,
      initialMode: ChatComposerMode.voice,
    );
    final gesture = await tester.startGesture(
      tester.getCenter(find.byKey(_holdToTalk)),
    );
    await tester.pump();
    final overlay = tester.widget<Semantics>(
      find.byKey(const Key('recording-overlay-semantics')),
    );
    expect(overlay.properties.liveRegion, isTrue);
    expect(overlay.properties.label, contains('录音中'));

    await gesture.up();
    await tester.pump();
    semantics.dispose();
  });

  testWidgets('dark recording state uses the on-red foreground', (
    tester,
  ) async {
    await _pumpComposer(
      tester,
      harness: harness,
      recording: true,
      initialMode: ChatComposerMode.voice,
      brightness: Brightness.dark,
    );

    final label = tester.widget<Text>(find.text('松开结束'));
    final icon = tester.widget<Icon>(
      find.descendant(
        of: find.byKey(_holdToTalk),
        matching: find.byIcon(Icons.mic),
      ),
    );
    expect(label.style!.color, AppTokens.dark().onRed);
    expect(icon.color, AppTokens.dark().onRed);
  });

  testWidgets('pressing the hold button while busy does nothing', (
    tester,
  ) async {
    await _pumpComposer(
      tester,
      harness: harness,
      enabled: false,
      busy: true,
      recording: true,
      initialMode: ChatComposerMode.voice,
    );

    final gesture = await tester.startGesture(
      tester.getCenter(find.byKey(_holdToTalk)),
    );
    await tester.pump();

    expect(find.byKey(_recordingOverlay), findsNothing);
    expect(harness.startCalls, 0);

    await gesture.up();
    await tester.pump();

    expect(harness.deliveries, isEmpty);
    expect(harness.cancelCalls, 0);
  });

  testWidgets('mode toggle ignores taps while busy', (tester) async {
    await _pumpComposer(tester, harness: harness, enabled: false, busy: true);

    expect(find.byKey(_textInput), findsOneWidget);
    await tester.tap(find.byKey(_modeToggle));
    await tester.pump();

    expect(find.byKey(_textInput), findsOneWidget);
    expect(find.byKey(_holdToTalk), findsNothing);
  });

  testWidgets('disabled composer blocks input and send', (tester) async {
    await _pumpComposer(
      tester,
      harness: harness,
      enabled: false,
      initialText: 'blocked',
    );

    expect(tester.widget<TextField>(find.byKey(_textInput)).enabled, isFalse);
    expect(tester.widget<IconButton>(find.byKey(_send)).onPressed, isNull);
    expect(
      tester.widget<IconButton>(find.byKey(_modeToggle)).onPressed,
      isNull,
    );

    await tester.tap(find.byKey(_send));
    await tester.pump();
    expect(harness.sentTexts, isEmpty);
  });
}
