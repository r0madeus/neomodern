import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// Legacy color aliases preserved for existing views while adopting the
/// Sharp High-Contrast Tool (Monochrome + REC) palette.
class AppColors {
  AppColors._();

  static const Color canvas = AppTheme.zinc950;
  static const Color sidebar = AppTheme.sidebar;
  static const Color surface = AppTheme.zinc900;
  static const Color surfaceHover = AppTheme.zinc800;
  static const Color border = AppTheme.zinc700;

  static const Color accent = AppTheme.accent500;
  static const Color accentMuted = AppTheme.accentMuted;

  static const Color textPrimary = AppTheme.zinc100;
  static const Color textSecondary = AppTheme.zinc400;
  static const Color textMuted = AppTheme.zinc500;
  static const Color danger = AppTheme.signalRec;
}

/// Cover-derived tint colors with restrained dark-graphite wash so cover art
/// adds subtle depth without breaking the Monochrome + REC instrument contrast.
@immutable
class CoverTint {
  const CoverTint({
    required this.top,
    required this.surface,
    required this.dim,
  });

  /// Top of the player or detail header gradient.
  final Color top;

  /// Mini player and lyrics card background.
  final Color surface;

  /// Inactive lyric lines or muted foreground accents on tinted surfaces.
  final Color dim;

  static const CoverTint neutral = CoverTint(
    top: Color(0xFF141418),
    surface: Color(0xFF111114),
    dim: Color(0xFF9A9AA3),
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CoverTint &&
          runtimeType == other.runtimeType &&
          top == other.top &&
          surface == other.surface &&
          dim == other.dim;

  @override
  int get hashCode => Object.hash(top, surface, dim);
}

/// Converts a 32-bit ARGB color integer into ultra-restrained graphite wash
/// cover tint colors so album art never muddies the high-contrast UI.
CoverTint tintFromArgb(int? argb) {
  if (argb == null) return CoverTint.neutral;

  final r = ((argb >> 16) & 0xFF) / 255.0;
  final g = ((argb >> 8) & 0xFF) / 255.0;
  final b = (argb & 0xFF) / 255.0;

  final maxChannel = math.max(r, math.max(g, b));
  final minChannel = math.min(r, math.min(g, b));
  final l = (maxChannel + minChannel) / 2.0;

  double h;
  double s;
  if (maxChannel == minChannel) {
    h = 0.0;
    s = 0.0;
  } else {
    final d = maxChannel - minChannel;
    s = d / (1.0 - (2.0 * l - 1.0).abs());
    if (maxChannel == r) {
      h = ((g - b) / d) % 6.0;
    } else if (maxChannel == g) {
      h = (b - r) / d + 2.0;
    } else {
      h = (r - g) / d + 4.0;
    }
    h = (h * 60.0 + 360.0) % 360.0;
  }

  final sat = math.min(s, 0.16);
  if (sat < 0.05) return CoverTint.neutral;

  return CoverTint(
    top: HSLColor.fromAHSL(1.0, h, sat, 0.12).toColor(),
    surface: HSLColor.fromAHSL(1.0, h, sat * 0.75, 0.09).toColor(),
    dim: HSLColor.fromAHSL(1.0, h, math.min(sat, 0.20), 0.68).toColor(),
  );
}

/// Convenience helper converting an optional [Color] into a [CoverTint].
CoverTint tintFromColor(Color? color) =>
    color == null ? CoverTint.neutral : tintFromArgb(color.toARGB32());

const List<Color> kGenrePalette = [
  Color(0xFF141418),
  Color(0xFF16161B),
  Color(0xFF131418),
  Color(0xFF17161A),
  Color(0xFF14171A),
  Color(0xFF18161B),
  Color(0xFF13161A),
  Color(0xFF181518),
  Color(0xFF151816),
  Color(0xFF141619),
  Color(0xFF191615),
  Color(0xFF15141A),
];

/// Deterministic dark-graphite surface tone for a genre or mix label,
/// matching `genreColor` in `src/lib/genreColor.ts` using 32-bit FNV-1a.
Color genreColor(String name) {
  final key = name.trim().toLowerCase();
  var hash = 2166136261;
  for (var i = 0; i < key.length; i++) {
    hash ^= key.codeUnitAt(i);
    // 32-bit multiply via low/high 16-bit split so native and web behave identically.
    final lo = (hash & 0xFFFF) * 16777619;
    final hi = (((hash >> 16) & 0xFFFF) * 16777619) << 16;
    hash = (lo + hi) & 0xFFFFFFFF;
  }
  return kGenrePalette[hash % kGenrePalette.length];
}

class AppTheme {
  AppTheme._();

  // Bundled offline SIL OFL font families
  static const String fontSans = 'EditorialSans';
  static const String fontSerif = 'EditorialSerif';
  static const String fontMono = 'EditorialMono';

  // Sharp High-Contrast Tool geometry tokens (Monochrome + REC)
  static const double radiusXs = 2.0;
  static const double radiusSm = 4.0;
  static const double radiusFull = 9999.0;

  // Signature monochrome & signal tones
  static const Color editorialPaper = Color(0xFFFAFAFA);
  static const Color editorialInk = Color(0xFF09090B);
  static const Color hairline = Color(0xFF27272C);
  static const Color hairlineStrong = Color(0xFF3A3A42);

  // Analog REC signal & semantic status tokens
  static const Color signalRec = Color(0xFFE5484D);
  static const Color signalRecMuted = Color(0x26E5484D);
  static const Color statusOk = Color(0xFF4ADE80);
  static const Color statusWarn = Color(0xFFF59E0B);

  // High-contrast monochrome accent scale (bone white primary, dark graphite fills)
  static const Color accent50 = Color(0xFFFAFAFA);
  static const Color accent100 = Color(0xFFF4F4F5);
  static const Color accent200 = Color(0xFFE4E4E7);
  static const Color accent300 = Color(0xFFD4D4D8);
  static const Color accent400 = Color(0xFFE4E4E7);
  static const Color accent500 = Color(0xFFFAFAFA);
  static const Color accent600 = Color(0xFF27272C);
  static const Color accent700 = Color(0xFF1E1E24);
  static const Color accent800 = Color(0xFF18181D);
  static const Color accent900 = Color(0xFF111114);
  static const Color accent950 = Color(0xFF09090B);

  // Pure graphite & bone-white neutral scale
  static const Color zinc50 = Color(0xFFF8F8FA);
  static const Color zinc100 = Color(0xFFFAFAFA);
  static const Color zinc200 = Color(0xFFE4E4E7);
  static const Color zinc300 = Color(0xFFC4C4CC);
  static const Color zinc400 = Color(0xFF9A9AA3);
  static const Color zinc500 = Color(0xFF63636B);
  static const Color zinc600 = Color(0xFF3A3A42);
  static const Color zinc700 = Color(0xFF27272C);
  static const Color zinc800 = Color(0xFF18181D);
  static const Color zinc900 = Color(0xFF111114);
  static const Color zinc950 = Color(0xFF09090B);

  static const Color sidebar = Color(0xFF0D0D10);
  static const Color accentMuted = Color(0x1EFFFFFF);
  static const Color danger = signalRec;

  /// Monochrome dark-graphite gradient for Favorites artwork tiles (paired
  /// with a REC signal accent icon).
  static const LinearGradient favoritesGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [
      Color(0xFF1C1C22),
      Color(0xFF111114),
    ],
  );

  /// Shared cover tint for Favorites views.
  static const CoverTint favoritesTint = CoverTint(
    top: Color(0xFF1A1214),
    surface: Color(0xFF111114),
    dim: Color(0xFF9A9AA3),
  );

  /// Sharp geometric display style for page titles, section headers, and active lyrics.
  static TextStyle displayStyle({
    double fontSize = 24,
    FontWeight fontWeight = FontWeight.w700,
    FontStyle fontStyle = FontStyle.normal,
    Color color = zinc100,
    double? height,
    double letterSpacing = -0.4,
  }) {
    return TextStyle(
      fontFamily: fontSans,
      fontSize: fontSize,
      fontWeight: fontWeight,
      fontStyle: fontStyle,
      color: color,
      height: height,
      letterSpacing: letterSpacing,
    );
  }

  /// Tabular monospace style for track numbers, durations, and technical metadata.
  static TextStyle monoStyle({
    double fontSize = 11.5,
    FontWeight fontWeight = FontWeight.w400,
    Color color = zinc400,
    double letterSpacing = 0.0,
    double? height,
  }) {
    return TextStyle(
      fontFamily: fontMono,
      fontSize: fontSize,
      fontWeight: fontWeight,
      color: color,
      letterSpacing: letterSpacing,
      height: height,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
  }

  /// Uppercase tracked technical kicker label (e.g. `ALBUM · 2018`, `LIBRARY`).
  static TextStyle kickerStyle({
    double fontSize = 10.5,
    Color color = zinc500,
    FontWeight fontWeight = FontWeight.w600,
  }) {
    return TextStyle(
      fontFamily: fontMono,
      fontSize: fontSize,
      fontWeight: fontWeight,
      color: color,
      letterSpacing: 1.2,
    );
  }

  static ThemeData get darkTheme => dark();
  static ThemeData get lightTheme => light();

  static ThemeData dark() {
    const colorScheme = ColorScheme.dark(
      primary: editorialPaper,
      onPrimary: editorialInk,
      secondary: signalRec,
      onSecondary: editorialPaper,
      surface: zinc900,
      onSurface: zinc100,
      outline: zinc700,
      error: signalRec,
      onError: editorialPaper,
    );

    final sharpSm = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(radiusSm),
      side: const BorderSide(color: hairline),
    );
    final sharpXs = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(radiusXs),
    );

    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      fontFamily: fontSans,
      colorScheme: colorScheme,
      scaffoldBackgroundColor: zinc950,
      cardColor: zinc900,
      dividerColor: hairline,
      splashFactory: NoSplash.splashFactory,
      highlightColor: Colors.transparent,
      cardTheme: CardThemeData(
        color: zinc900,
        elevation: 0,
        shape: sharpSm,
        margin: EdgeInsets.zero,
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: zinc900,
        elevation: 0,
        shape: sharpSm,
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: zinc900,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(radiusSm)),
          side: BorderSide(color: hairline),
        ),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: const Color(0xFF141418),
        elevation: 0,
        shape: sharpSm,
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: editorialPaper,
          foregroundColor: editorialInk,
          elevation: 0,
          shape: sharpXs,
          textStyle: const TextStyle(
            fontFamily: fontSans,
            fontSize: 13,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: zinc100,
          side: const BorderSide(color: hairline),
          shape: sharpXs,
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: zinc200,
          shape: sharpXs,
        ),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: zinc900,
        selectedColor: editorialPaper,
        disabledColor: zinc900,
        labelStyle: const TextStyle(
          fontFamily: fontSans,
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: zinc200,
        ),
        secondaryLabelStyle: const TextStyle(
          fontFamily: fontSans,
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: editorialInk,
        ),
        side: const BorderSide(color: hairline),
        shape: sharpXs,
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: const Color(0xFF141418),
        contentTextStyle: const TextStyle(
          fontFamily: fontSans,
          fontSize: 13,
          color: zinc100,
        ),
        elevation: 0,
        shape: sharpSm,
      ),
      textTheme: const TextTheme(
        headlineSmall: TextStyle(
          fontFamily: fontSans,
          fontSize: 22,
          fontWeight: FontWeight.w700,
          color: zinc100,
          letterSpacing: -0.4,
        ),
        titleMedium: TextStyle(
          fontFamily: fontSans,
          fontSize: 15,
          fontWeight: FontWeight.w600,
          color: zinc100,
        ),
        bodyMedium: TextStyle(
          fontFamily: fontSans,
          fontSize: 13,
          color: zinc100,
        ),
        bodySmall: TextStyle(
          fontFamily: fontSans,
          fontSize: 12,
          color: zinc400,
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: zinc900,
        isDense: true,
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        hintStyle: const TextStyle(color: zinc500, fontSize: 13),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radiusXs),
          borderSide: const BorderSide(color: hairline),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radiusXs),
          borderSide: const BorderSide(color: hairline),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radiusXs),
          borderSide: const BorderSide(color: editorialPaper),
        ),
      ),
      sliderTheme: SliderThemeData(
        trackHeight: 3.0,
        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5.0),
        overlayShape: const RoundSliderOverlayShape(overlayRadius: 11),
        activeTrackColor: editorialPaper,
        inactiveTrackColor: zinc700,
        thumbColor: editorialPaper,
        overlayColor: editorialPaper.withValues(alpha: 0.14),
      ),
      scrollbarTheme: ScrollbarThemeData(
        thumbColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.hovered) ||
              states.contains(WidgetState.dragged)) {
            return const Color(0x66FAFAFA);
          }
          return const Color(0x2EFAFAFA);
        }),
        trackColor: WidgetStateProperty.all(Colors.transparent),
        trackBorderColor: WidgetStateProperty.all(Colors.transparent),
        radius: const Radius.circular(radiusXs),
        thickness: WidgetStateProperty.all(3.0),
      ),
    );
  }

  static ThemeData light() {
    const colorScheme = ColorScheme.light(
      primary: editorialInk,
      onPrimary: editorialPaper,
      secondary: Color(0xFFDC2626),
      onSecondary: Colors.white,
      surface: Colors.white,
      onSurface: zinc950,
      surfaceContainerHighest: zinc200,
      outline: zinc200,
      error: Color(0xFFDC2626),
      onError: Colors.white,
    );

    final sharpSm = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(radiusSm),
      side: const BorderSide(color: zinc200),
    );
    final sharpXs = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(radiusXs),
    );

    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.light,
      fontFamily: fontSans,
      colorScheme: colorScheme,
      scaffoldBackgroundColor: zinc50,
      cardColor: Colors.white,
      dividerColor: zinc200,
      splashFactory: NoSplash.splashFactory,
      highlightColor: Colors.transparent,
      cardTheme: CardThemeData(
        color: Colors.white,
        elevation: 0,
        shape: sharpSm,
        margin: EdgeInsets.zero,
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: Colors.white,
        elevation: 0,
        shape: sharpSm,
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: editorialInk,
          foregroundColor: editorialPaper,
          elevation: 0,
          shape: sharpXs,
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: zinc950,
          side: const BorderSide(color: zinc200),
          shape: sharpXs,
        ),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: Colors.white,
        selectedColor: editorialInk,
        labelStyle: const TextStyle(
          fontFamily: fontSans,
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: zinc950,
        ),
        secondaryLabelStyle: const TextStyle(
          fontFamily: fontSans,
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: editorialPaper,
        ),
        side: const BorderSide(color: zinc200),
        shape: sharpXs,
      ),
      textTheme: const TextTheme(
        headlineSmall: TextStyle(
          fontFamily: fontSans,
          fontSize: 22,
          fontWeight: FontWeight.w700,
          color: zinc950,
          letterSpacing: -0.4,
        ),
        titleMedium: TextStyle(
          fontFamily: fontSans,
          fontSize: 15,
          fontWeight: FontWeight.w600,
          color: zinc950,
        ),
        bodyMedium: TextStyle(
          fontFamily: fontSans,
          fontSize: 13,
          color: zinc950,
        ),
        bodySmall: TextStyle(
          fontFamily: fontSans,
          fontSize: 12,
          color: zinc500,
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: Colors.white,
        isDense: true,
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        hintStyle: const TextStyle(color: zinc500, fontSize: 13),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radiusXs),
          borderSide: const BorderSide(color: zinc200),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radiusXs),
          borderSide: const BorderSide(color: zinc200),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radiusXs),
          borderSide: const BorderSide(color: editorialInk),
        ),
      ),
      sliderTheme: SliderThemeData(
        trackHeight: 3.0,
        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5.0),
        overlayShape: const RoundSliderOverlayShape(overlayRadius: 11),
        activeTrackColor: editorialInk,
        inactiveTrackColor: zinc300,
        thumbColor: editorialInk,
        overlayColor: editorialInk.withValues(alpha: 0.14),
      ),
      scrollbarTheme: ScrollbarThemeData(
        thumbColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.hovered) ||
              states.contains(WidgetState.dragged)) {
            return const Color(0x6B09090B);
          }
          return const Color(0x3809090B);
        }),
        trackColor: WidgetStateProperty.all(Colors.transparent),
        trackBorderColor: WidgetStateProperty.all(Colors.transparent),
        radius: const Radius.circular(radiusXs),
        thickness: WidgetStateProperty.all(3.0),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: editorialInk,
        contentTextStyle: const TextStyle(
          fontFamily: fontSans,
          fontSize: 13,
          color: editorialPaper,
        ),
        elevation: 0,
        shape: sharpSm,
      ),
    );
  }
}

String formatDuration(double? seconds) {
  if (seconds == null || !seconds.isFinite || seconds < 0) {
    return '--:--';
  }
  final totalSeconds = seconds.floor();
  final hours = totalSeconds ~/ 3600;
  final minutes = (totalSeconds % 3600) ~/ 60;
  final secs = totalSeconds % 60;
  final mm = minutes.toString().padLeft(hours > 0 ? 2 : 1, '0');
  final ss = secs.toString().padLeft(2, '0');
  if (hours > 0) {
    return '$hours:$mm:$ss';
  }
  return '$mm:$ss';
}

String formatDurationMs(BigInt? ms) {
  if (ms == null) return '--:--';
  return formatDuration(ms.toDouble() / 1000.0);
}

String formatListeningDuration(BigInt ms) {
  final totalSeconds = ms.toInt() ~/ 1000;
  if (totalSeconds <= 0) return '0m';
  final hours = totalSeconds ~/ 3600;
  final minutes = (totalSeconds % 3600) ~/ 60;
  if (hours > 0) {
    return '${hours}h ${minutes}m';
  }
  if (minutes > 0) {
    return '${minutes}m';
  }
  return '${totalSeconds}s';
}
