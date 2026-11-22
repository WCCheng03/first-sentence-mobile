import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/theme.dart';
import 'package:first_sentence_mobile/core/ui/pills.dart';

const _pillKey = Key('pill-under-test');

double _contrastRatio(Color foreground, Color background) {
  final foregroundLuminance = foreground.computeLuminance();
  final backgroundLuminance = background.computeLuminance();
  final lighter = math.max(foregroundLuminance, backgroundLuminance);
  final darker = math.min(foregroundLuminance, backgroundLuminance);
  return (lighter + 0.05) / (darker + 0.05);
}

Color _textColor(WidgetTester tester) {
  final text = tester.widget<Text>(find.text('State'));
  return text.style!.color!;
}

Color _background(WidgetTester tester) {
  final container = tester.widget<Container>(
    find
        .descendant(of: find.byKey(_pillKey), matching: find.byType(Container))
        .first,
  );
  return (container.decoration! as BoxDecoration).color!;
}

Future<AppTokens> _pumpPill(
  WidgetTester tester, {
  required Brightness brightness,
  required Color Function(AppTokens) colorForTokens,
  bool filled = false,
}) async {
  late AppTokens tokens;
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(brightness),
      home: Scaffold(
        body: Builder(
          builder: (context) {
            tokens = context.tokens;
            return Center(
              child: Pill(
                key: _pillKey,
                label: 'State',
                color: colorForTokens(tokens),
                filled: filled,
                dense: true,
              ),
            );
          },
        ),
      ),
    ),
  );
  return tokens;
}

void main() {
  final semanticColors = <(String, Color Function(AppTokens))>[
    ('amber', (tokens) => tokens.amber),
    ('green', (tokens) => tokens.green),
    ('red', (tokens) => tokens.red),
    ('primary', (tokens) => tokens.primary),
    ('inkSoft', (tokens) => tokens.inkSoft),
  ];

  test('semantic text tokens meet AA on paper and canvas', () {
    for (final tokens in [AppTokens.light(), AppTokens.dark()]) {
      final textColors = [
        tokens.amberText,
        tokens.greenText,
        tokens.redText,
        tokens.primaryText,
      ];
      for (final textColor in textColors) {
        for (final background in [
          tokens.paper,
          tokens.paperMuted,
          tokens.canvas,
        ]) {
          expect(
            _contrastRatio(textColor, background),
            greaterThanOrEqualTo(4.5),
          );
        }
      }
    }
  });

  test(
    'semanticTextFor maps raw state colors without changing unknown hues',
    () {
      for (final tokens in [AppTokens.light(), AppTokens.dark()]) {
        expect(tokens.semanticTextFor(tokens.amber), tokens.amberText);
        expect(tokens.semanticTextFor(tokens.green), tokens.greenText);
        expect(tokens.semanticTextFor(tokens.red), tokens.redText);
        expect(tokens.semanticTextFor(tokens.primary), tokens.primaryText);
        expect(tokens.semanticTextFor(tokens.inkSoft), tokens.ink);
        expect(tokens.semanticTextFor(tokens.ink), tokens.ink);
      }
    },
  );

  for (final brightness in [Brightness.light, Brightness.dark]) {
    for (final (name, selectColor) in semanticColors) {
      testWidgets('$name tinted pill text meets AA in ${brightness.name}', (
        tester,
      ) async {
        final tokens = await _pumpPill(
          tester,
          brightness: brightness,
          colorForTokens: selectColor,
        );
        final effectiveBackground = Color.alphaBlend(
          _background(tester),
          tokens.paper,
        );

        expect(
          _contrastRatio(_textColor(tester), effectiveBackground),
          greaterThanOrEqualTo(4.5),
          reason: '$name text must remain legible on its 12% tint',
        );
      });
    }

    for (final (name, selectColor) in semanticColors) {
      testWidgets('$name filled pill keeps a legible on-fill foreground in '
          '${brightness.name}', (tester) async {
        final tokens = await _pumpPill(
          tester,
          brightness: brightness,
          colorForTokens: selectColor,
          filled: true,
        );
        final color = selectColor(tokens);
        final textColor = _textColor(tester);

        expect(
          textColor,
          anyOf(Colors.white, AppTokens.inkOnLight),
          reason: '$name filled pills must not use semantic text tokens',
        );
        expect(
          _contrastRatio(textColor, color),
          greaterThanOrEqualTo(4.5),
          reason: '$name filled pill foreground must remain legible',
        );
      });
    }
  }
}
