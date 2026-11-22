import 'package:flutter/material.dart';

/// Design language: "study card".
///
/// The product schedules memory: a word is an index card that moves through
/// NEW -> LEARNING -> REVIEW as FSRS reschedules it. The visual system is built
/// from that world — ink on paper, a hairline grid, and one signature element
/// (the memory scale) that shows where a word sits in memory. State and rating
/// colors are structural, not decorative: they encode real backend enums.

/// Spacing scale (4pt base).
abstract final class AppSpacing {
  static const double xs = 4;
  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double xl = 24;
  static const double xxl = 32;
}

/// Corner radii.
abstract final class AppRadius {
  static const double sm = 10;
  static const double md = 14;
  static const double lg = 20;
  static const double pill = 999;
}

/// Type scale. Numbers use tabular figures so counts and intervals do not
/// jitter as they update — the app is data-dense and this keeps columns honest.
abstract final class AppType {
  static const display = TextStyle(
    fontSize: 34,
    fontWeight: FontWeight.w700,
    letterSpacing: -0.6,
    height: 1.05,
  );
  static const title = TextStyle(
    fontSize: 22,
    fontWeight: FontWeight.w700,
    letterSpacing: -0.2,
    height: 1.2,
  );
  static const headline = TextStyle(
    fontSize: 17,
    fontWeight: FontWeight.w600,
    height: 1.25,
  );
  static const body = TextStyle(
    fontSize: 15,
    fontWeight: FontWeight.w400,
    height: 1.45,
  );
  static const label = TextStyle(fontSize: 13, fontWeight: FontWeight.w600);
  static const eyebrow = TextStyle(
    fontSize: 11,
    fontWeight: FontWeight.w700,
    letterSpacing: 1.1,
  );
  static const caption = TextStyle(fontSize: 12, fontWeight: FontWeight.w500);

  /// Tabular figures for any number that sits in a column or updates in place.
  static const numeric = <FontFeature>[FontFeature.tabularFigures()];
}

/// Semantic colors resolved per brightness. Widgets read these through
/// [AppTokensX.tokens] so light/dark stay in one place.
@immutable
class AppTokens extends ThemeExtension<AppTokens> {
  const AppTokens({
    required this.canvas,
    required this.paper,
    required this.paperMuted,
    required this.line,
    required this.ink,
    required this.inkSoft,
    required this.primary,
    required this.onPrimary,
    required this.amber,
    required this.amberText,
    required this.green,
    required this.greenText,
    required this.red,
    required this.onRed,
    required this.redText,
    required this.primaryText,
  });

  final Color canvas;
  final Color paper;
  final Color paperMuted;
  final Color line;
  final Color ink;
  final Color inkSoft;
  final Color primary;
  final Color onPrimary;
  final Color amber;
  final Color amberText;
  final Color green;
  final Color greenText;
  final Color red;
  final Color onRed;
  final Color redText;
  final Color primaryText;

  /// Text color for a *light* fill (e.g. a filled pill) in either theme. The
  /// brand fills are light in both light and dark mode, so the on-fill ink must
  /// stay dark — `ink` alone would be near-white in dark mode and vanish.
  static const Color inkOnLight = Color(0xFF16212C);

  factory AppTokens.light() => const AppTokens(
    canvas: Color(0xFFEEF2F6),
    paper: Color(0xFFFFFFFF),
    paperMuted: Color(0xFFF6F8FA),
    line: Color(0xFFE1E7ED),
    ink: Color(0xFF16212C),
    inkSoft: Color(0xFF5A6B7B),
    primary: Color(0xFF2F5D8A),
    onPrimary: Color(0xFFFFFFFF),
    amber: Color(0xFFC97716),
    amberText: Color(0xFF7A4306),
    green: Color(0xFF2E7D5B),
    greenText: Color(0xFF1F6648),
    red: Color(0xFFBF4438),
    onRed: Color(0xFFFFFFFF),
    redText: Color(0xFFA83B31),
    primaryText: Color(0xFF2F5D8A),
  );

  factory AppTokens.dark() => const AppTokens(
    canvas: Color(0xFF0E141B),
    paper: Color(0xFF161F29),
    paperMuted: Color(0xFF1C2733),
    line: Color(0xFF27333F),
    ink: Color(0xFFE9EFF5),
    inkSoft: Color(0xFF98A8B8),
    primary: Color(0xFF7FB2E0),
    onPrimary: Color(0xFF0E141B),
    amber: Color(0xFFE0A252),
    amberText: Color(0xFFE0A252),
    green: Color(0xFF5FBF95),
    greenText: Color(0xFF5FBF95),
    red: Color(0xFFE4837A),
    onRed: inkOnLight,
    redText: Color(0xFFE4837A),
    primaryText: Color(0xFF7FB2E0),
  );

  @override
  AppTokens copyWith({
    Color? canvas,
    Color? paper,
    Color? paperMuted,
    Color? line,
    Color? ink,
    Color? inkSoft,
    Color? primary,
    Color? onPrimary,
    Color? amber,
    Color? amberText,
    Color? green,
    Color? greenText,
    Color? red,
    Color? onRed,
    Color? redText,
    Color? primaryText,
  }) => AppTokens(
    canvas: canvas ?? this.canvas,
    paper: paper ?? this.paper,
    paperMuted: paperMuted ?? this.paperMuted,
    line: line ?? this.line,
    ink: ink ?? this.ink,
    inkSoft: inkSoft ?? this.inkSoft,
    primary: primary ?? this.primary,
    onPrimary: onPrimary ?? this.onPrimary,
    amber: amber ?? this.amber,
    amberText: amberText ?? this.amberText,
    green: green ?? this.green,
    greenText: greenText ?? this.greenText,
    red: red ?? this.red,
    onRed: onRed ?? this.onRed,
    redText: redText ?? this.redText,
    primaryText: primaryText ?? this.primaryText,
  );

  @override
  AppTokens lerp(ThemeExtension<AppTokens>? other, double t) {
    if (other is! AppTokens) return this;
    return AppTokens(
      canvas: Color.lerp(canvas, other.canvas, t)!,
      paper: Color.lerp(paper, other.paper, t)!,
      paperMuted: Color.lerp(paperMuted, other.paperMuted, t)!,
      line: Color.lerp(line, other.line, t)!,
      ink: Color.lerp(ink, other.ink, t)!,
      inkSoft: Color.lerp(inkSoft, other.inkSoft, t)!,
      primary: Color.lerp(primary, other.primary, t)!,
      onPrimary: Color.lerp(onPrimary, other.onPrimary, t)!,
      amber: Color.lerp(amber, other.amber, t)!,
      amberText: Color.lerp(amberText, other.amberText, t)!,
      green: Color.lerp(green, other.green, t)!,
      greenText: Color.lerp(greenText, other.greenText, t)!,
      red: Color.lerp(red, other.red, t)!,
      onRed: Color.lerp(onRed, other.onRed, t)!,
      redText: Color.lerp(redText, other.redText, t)!,
      primaryText: Color.lerp(primaryText, other.primaryText, t)!,
    );
  }

  /// Resolves the foreground for semantic text while preserving the raw hue
  /// for spines, icons, fills, and progress graphics.
  Color semanticTextFor(Color color) {
    if (color == amber) return amberText;
    if (color == green) return greenText;
    if (color == red) return redText;
    if (color == primary) return primaryText;
    if (color == inkSoft) return ink;
    return color;
  }
}

extension AppTokensX on BuildContext {
  AppTokens get tokens => Theme.of(this).extension<AppTokens>()!;
}

ThemeData buildAppTheme([Brightness brightness = Brightness.light]) {
  final tokens = brightness == Brightness.dark
      ? AppTokens.dark()
      : AppTokens.light();
  final scheme =
      ColorScheme.fromSeed(
        seedColor: tokens.primary,
        brightness: brightness,
      ).copyWith(
        primary: tokens.primary,
        onPrimary: tokens.onPrimary,
        surface: tokens.canvas,
        onSurface: tokens.ink,
        outline: tokens.line,
        outlineVariant: tokens.line,
      );

  final inputBorder = OutlineInputBorder(
    borderRadius: BorderRadius.circular(AppRadius.md),
    borderSide: BorderSide(color: tokens.line),
  );

  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: tokens.canvas,
    extensions: [tokens],
    textTheme: const TextTheme().apply(
      bodyColor: tokens.ink,
      displayColor: tokens.ink,
    ),
    appBarTheme: AppBarTheme(
      backgroundColor: tokens.canvas,
      surfaceTintColor: Colors.transparent,
      foregroundColor: tokens.ink,
      elevation: 0,
      centerTitle: false,
      titleTextStyle: AppType.title.copyWith(color: tokens.ink),
    ),
    dividerTheme: DividerThemeData(color: tokens.line, thickness: 1, space: 1),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: tokens.paper,
      border: inputBorder,
      enabledBorder: inputBorder,
      focusedBorder: inputBorder.copyWith(
        borderSide: BorderSide(color: tokens.primary, width: 1.6),
      ),
      labelStyle: AppType.body.copyWith(color: tokens.inkSoft),
      hintStyle: AppType.body.copyWith(color: tokens.inkSoft),
      contentPadding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.lg,
        vertical: AppSpacing.lg,
      ),
    ),
    cardTheme: CardThemeData(
      color: tokens.paper,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.lg),
        side: BorderSide(color: tokens.line),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: tokens.primary,
        foregroundColor: tokens.onPrimary,
        minimumSize: const Size(0, 52),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.md),
        ),
        textStyle: AppType.headline,
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: tokens.ink,
        minimumSize: const Size(0, 52),
        side: BorderSide(color: tokens.line),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.md),
        ),
        textStyle: AppType.headline,
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: tokens.primary,
        textStyle: AppType.label,
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: tokens.ink,
      contentTextStyle: AppType.body.copyWith(color: tokens.canvas),
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.md),
      ),
    ),
    chipTheme: ChipThemeData(
      side: BorderSide(color: tokens.line),
      backgroundColor: tokens.paper,
      labelStyle: AppType.caption.copyWith(color: tokens.ink),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      color: tokens.primary,
      linearTrackColor: tokens.line,
      circularTrackColor: tokens.line,
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: tokens.paper,
      surfaceTintColor: Colors.transparent,
      indicatorColor: tokens.primary.withValues(alpha: 0.14),
      elevation: 0,
      height: 68,
      labelTextStyle: WidgetStateProperty.resolveWith(
        (states) => AppType.caption.copyWith(
          color: states.contains(WidgetState.selected)
              ? tokens.primary
              : tokens.inkSoft,
          fontWeight: states.contains(WidgetState.selected)
              ? FontWeight.w700
              : FontWeight.w500,
        ),
      ),
      iconTheme: WidgetStateProperty.resolveWith(
        (states) => IconThemeData(
          color: states.contains(WidgetState.selected)
              ? tokens.primary
              : tokens.inkSoft,
        ),
      ),
    ),
  );
}
