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
  static const double pageGutter = 20;
  static const pagePadding = EdgeInsets.fromLTRB(
    pageGutter,
    lg,
    pageGutter,
    xxl,
  );
}

/// Corner radii.
abstract final class AppRadius {
  static const double sm = 10;
  static const double md = 14;
  static const double lg = 18;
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

  /// Dark foreground for light semantic fills in either theme.
  static const Color inkOnLight = Color(0xFF15243A);

  factory AppTokens.light() => const AppTokens(
    canvas: Color(0xFFF5F7FB),
    paper: Color(0xFFFFFFFF),
    paperMuted: Color(0xFFECF1F7),
    line: Color(0xFFDFE5EE),
    ink: inkOnLight,
    inkSoft: Color(0xFF4E6075),
    primary: Color(0xFF24568C),
    onPrimary: Color(0xFFFFFFFF),
    amber: Color(0xFFC97716),
    amberText: Color(0xFF7A4306),
    green: Color(0xFF2E7D5B),
    greenText: Color(0xFF1F6648),
    red: Color(0xFFBF4438),
    onRed: Color(0xFFFFFFFF),
    redText: Color(0xFFA83B31),
    primaryText: Color(0xFF24568C),
  );

  factory AppTokens.dark() => const AppTokens(
    canvas: Color(0xFF101822),
    paper: Color(0xFF182331),
    paperMuted: Color(0xFF202E40),
    line: Color(0xFF344255),
    ink: Color(0xFFEEF3FB),
    inkSoft: Color(0xFFB1BED0),
    primary: Color(0xFFA4CCFF),
    onPrimary: Color(0xFF122F4E),
    amber: Color(0xFFE0A252),
    amberText: Color(0xFFE0A252),
    green: Color(0xFF5FBF95),
    greenText: Color(0xFF5FBF95),
    red: Color(0xFFE4837A),
    onRed: inkOnLight,
    redText: Color(0xFFE4837A),
    primaryText: Color(0xFFA4CCFF),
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
  final seedScheme = ColorScheme.fromSeed(
    seedColor: AppTokens.light().primary,
    brightness: brightness,
  );
  final accentSurface = Color.alphaBlend(
    tokens.primary.withValues(alpha: 0.12),
    tokens.paper,
  );
  final controlOutline = Color.alphaBlend(
    tokens.inkSoft.withValues(
      alpha: brightness == Brightness.dark ? 0.60 : 0.82,
    ),
    tokens.paper,
  );
  final scheme = seedScheme.copyWith(
    primary: tokens.primary,
    onPrimary: tokens.onPrimary,
    secondaryContainer: accentSurface,
    onSecondaryContainer: tokens.primaryText,
    surface: tokens.canvas,
    onSurface: tokens.ink,
    onSurfaceVariant: tokens.inkSoft,
    surfaceContainerLowest: tokens.paper,
    surfaceContainerLow: tokens.paper,
    surfaceContainer: tokens.paperMuted,
    surfaceContainerHigh: tokens.paperMuted,
    outline: controlOutline,
    outlineVariant: tokens.line,
    error: tokens.redText,
    onError: tokens.onRed,
  );

  final controlRadius = BorderRadius.circular(AppRadius.md);
  final controlShape = RoundedRectangleBorder(borderRadius: controlRadius);
  final surfaceShape = RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(AppRadius.lg),
  );
  final inputBorder = OutlineInputBorder(
    borderRadius: controlRadius,
    borderSide: BorderSide(color: controlOutline),
  );
  final navigationLabel = AppType.label.copyWith(color: tokens.inkSoft);
  final selectedNavigationLabel = navigationLabel.copyWith(
    color: tokens.primaryText,
    fontWeight: FontWeight.w700,
  );

  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: tokens.canvas,
    extensions: [tokens],
    textTheme: const TextTheme(
      titleLarge: AppType.title,
      titleMedium: AppType.headline,
      bodyLarge: AppType.body,
    ).apply(bodyColor: tokens.ink, displayColor: tokens.ink),
    appBarTheme: AppBarTheme(
      backgroundColor: tokens.canvas,
      surfaceTintColor: Colors.transparent,
      foregroundColor: tokens.ink,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleTextStyle: AppType.title.copyWith(color: tokens.ink),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: tokens.paper,
      surfaceTintColor: Colors.transparent,
      shape: surfaceShape,
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: tokens.paper,
      surfaceTintColor: Colors.transparent,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(AppRadius.lg)),
      ),
    ),
    dividerTheme: DividerThemeData(color: tokens.line, thickness: 1, space: 1),
    listTileTheme: ListTileThemeData(
      iconColor: tokens.inkSoft,
      textColor: tokens.ink,
      titleTextStyle: AppType.body.copyWith(
        color: tokens.ink,
        fontWeight: FontWeight.w600,
      ),
      subtitleTextStyle: AppType.caption.copyWith(color: tokens.inkSoft),
    ),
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
      shape: surfaceShape.copyWith(side: BorderSide(color: tokens.line)),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(0, 52),
        shape: controlShape,
        textStyle: AppType.body.copyWith(fontWeight: FontWeight.w600),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: tokens.ink,
        minimumSize: const Size(0, 52),
        side: BorderSide(color: tokens.line),
        shape: controlShape,
        textStyle: AppType.body.copyWith(fontWeight: FontWeight.w600),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: tokens.primary,
        textStyle: AppType.label,
      ),
    ),
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: tokens.primary,
      selectionColor: tokens.primary.withValues(alpha: 0.26),
      selectionHandleColor: tokens.primary,
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: tokens.ink,
      contentTextStyle: AppType.body.copyWith(color: tokens.canvas),
      behavior: SnackBarBehavior.floating,
      shape: controlShape,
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
      indicatorColor: accentSurface,
      indicatorShape: controlShape,
      elevation: 0,
      height: 68,
      labelTextStyle: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.selected)
            ? selectedNavigationLabel
            : navigationLabel,
      ),
      iconTheme: WidgetStateProperty.resolveWith(
        (states) => IconThemeData(
          color: states.contains(WidgetState.selected)
              ? tokens.primary
              : tokens.inkSoft,
        ),
      ),
    ),
    navigationRailTheme: NavigationRailThemeData(
      backgroundColor: tokens.paper,
      useIndicator: true,
      indicatorColor: accentSurface,
      indicatorShape: controlShape,
      selectedLabelTextStyle: selectedNavigationLabel,
      unselectedLabelTextStyle: navigationLabel,
      selectedIconTheme: IconThemeData(color: tokens.primaryText),
      unselectedIconTheme: IconThemeData(color: tokens.inkSoft),
    ),
  );
}
