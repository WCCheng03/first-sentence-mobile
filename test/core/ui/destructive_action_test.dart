import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/theme.dart';
import 'package:first_sentence_mobile/core/ui/destructive_action.dart';

void main() {
  for (final brightness in [Brightness.light, Brightness.dark]) {
    testWidgets('destructive button style is red in ${brightness.name}', (
      tester,
    ) async {
      late ButtonStyle style;
      late AppTokens tokens;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(brightness),
          home: Builder(
            builder: (context) {
              tokens = context.tokens;
              style = destructiveFilledButtonStyle(context);
              return const SizedBox.shrink();
            },
          ),
        ),
      );

      expect(style.backgroundColor!.resolve(<WidgetState>{}), tokens.red);
      expect(style.foregroundColor!.resolve(<WidgetState>{}), tokens.onRed);
      final foreground = tokens.onRed.computeLuminance();
      final background = tokens.red.computeLuminance();
      final lighter = foreground > background ? foreground : background;
      final darker = foreground > background ? background : foreground;
      final contrast = (lighter + 0.05) / (darker + 0.05);
      expect(contrast, greaterThanOrEqualTo(4.5));
    });
  }
}
