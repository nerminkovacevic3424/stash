import 'package:flutter/material.dart';


const folderColors = <Color>[
  Color(0xFF5B5BD6), // indigo
  Color(0xFFE5484D), // red
  Color(0xFFF76B15), // orange
  Color(0xFFFFB224), // amber
  Color(0xFF30A46C), // green
  Color(0xFF12A594), // teal
  Color(0xFF0090FF), // blue
  Color(0xFFD6409F), // pink
];

Color folderColor(int index) => folderColors[index % folderColors.length];

const folderEmojis = [
  '📁',
  '🍳',
  '🍝',
  '🍰',
  '☕',
  '🍹',
  '✈️',
  '🏝️',
  '🏔️',
  '🏋️',
  '🧘',
  '🏃',
  '👗',
  '💄',
  '🛍️',
  '🏠',
  '🛋️',
  '🌱',
  '🎨',
  '📸',
  '🎬',
  '🎵',
  '🎮',
  '📚',
  '💡',
  '💻',
  '💰',
  '🧠',
  '😂',
  '🐶',
  '🐱',
  '👶',
  '🎁',
  '💍',
  '🚗',
  '⚽',
  '🔧',
  '❤️',
  '⭐',
  '🔥',
];

/// The website's palette (swoopsy-web src/styles.css), so the app and the
/// site look the same: neutral grays, thin borders and the indigo accent.
class Palette {
  const Palette({
    required this.accent,
    required this.accentText,
    required this.bg,
    required this.surface,
    required this.surface2,
    required this.surface3,
    required this.border,
    required this.borderStrong,
    required this.text,
    required this.text2,
    required this.text3,
    required this.danger,
  });
  final Color accent, accentText, bg, surface, surface2, surface3, border, borderStrong, text, text2, text3, danger;

  static const light = Palette(
    accent: Color(0xFF5B5BD6),
    accentText: Color(0xFF4A4AC0),
    bg: Color(0xFFF7F7F9),
    surface: Color(0xFFFCFCFD),
    surface2: Color(0xFFF0F0F3),
    surface3: Color(0xFFE8E8EC),
    border: Color(0xFFE4E4E9),
    borderStrong: Color(0xFFD0D0D7),
    text: Color(0xFF1C1C22),
    text2: Color(0xFF60606C),
    text3: Color(0xFF8B8B96),
    danger: Color(0xFFE5484D),
  );

  static const dark = Palette(
    accent: Color(0xFF8E8EF5),
    accentText: Color(0xFFA8A8FA),
    bg: Color(0xFF0C0C0E),
    surface: Color(0xFF111113),
    surface2: Color(0xFF19191D),
    surface3: Color(0xFF222227),
    border: Color(0xFF26262C),
    borderStrong: Color(0xFF35353D),
    text: Color(0xFFEDEDF0),
    text2: Color(0xFFA4A4AE),
    text3: Color(0xFF74747E),
    danger: Color(0xFFFF6369),
  );

  static Palette of(BuildContext context) => Theme.of(context).brightness == Brightness.dark ? dark : light;
}

/// Corner radii from the website.
const radiusSm = 8.0;
const radius = 12.0;
const radiusLg = 16.0;

/// A flat card like the website's: surface color, thin border, 16px corners.
BoxDecoration cardDecoration(BuildContext context, {double r = radiusLg}) {
  final p = Palette.of(context);
  return BoxDecoration(
    color: p.surface,
    borderRadius: BorderRadius.circular(r),
    border: Border.all(color: p.border),
  );
}

/// For the few filled buttons that should span the screen (forms, sheets).
final fullWidthButton = FilledButton.styleFrom(minimumSize: const Size.fromHeight(48));

/// [fontFamily] is only set by the screenshot harness; devices use the system font.
ThemeData buildTheme(Brightness brightness, {String? fontFamily, List<String>? fontFamilyFallback}) {
  final dark = brightness == Brightness.dark;
  final p = dark ? Palette.dark : Palette.light;
  final soft = Color.alphaBlend(p.accent.withValues(alpha: dark ? 0.16 : 0.12), p.surface);
  final scheme = ColorScheme(
    brightness: brightness,
    primary: p.accent,
    onPrimary: dark ? const Color(0xFF14143A) : Colors.white,
    primaryContainer: soft,
    onPrimaryContainer: p.accentText,
    secondary: p.accent,
    onSecondary: dark ? const Color(0xFF14143A) : Colors.white,
    secondaryContainer: soft,
    onSecondaryContainer: p.accentText,
    tertiary: const Color(0xFFD6409F),
    onTertiary: Colors.white,
    tertiaryContainer: soft,
    onTertiaryContainer: p.accentText,
    error: p.danger,
    onError: Colors.white,
    errorContainer: p.danger.withValues(alpha: 0.14),
    onErrorContainer: p.danger,
    surface: p.bg,
    onSurface: p.text,
    onSurfaceVariant: p.text2,
    surfaceContainerLowest: p.bg,
    surfaceContainerLow: p.surface,
    surfaceContainer: p.surface,
    surfaceContainerHigh: p.surface2,
    surfaceContainerHighest: p.surface3,
    surfaceDim: p.bg,
    surfaceBright: p.surface2,
    outline: p.borderStrong,
    outlineVariant: p.border,
    inverseSurface: p.text,
    onInverseSurface: p.bg,
    inversePrimary: p.accentText,
    shadow: Colors.black,
    scrim: Colors.black,
    surfaceTint: Colors.transparent,
  );
  TextStyle style({double? size, FontWeight? weight, Color? color, double? spacing}) => TextStyle(
    fontFamily: fontFamily,
    fontFamilyFallback: fontFamilyFallback,
    fontSize: size,
    fontWeight: weight,
    color: color,
    letterSpacing: spacing,
  );
  final base = ThemeData(brightness: brightness, fontFamily: fontFamily, fontFamilyFallback: fontFamilyFallback);
  // The website's type: 14px body, tight bold headings.
  final text = base.textTheme
      .copyWith(
        headlineLarge: style(size: 26, weight: FontWeight.w700, spacing: -0.4),
        headlineMedium: style(size: 24, weight: FontWeight.w700, spacing: -0.3),
        headlineSmall: style(size: 22, weight: FontWeight.w700, spacing: -0.3),
        titleLarge: style(size: 19, weight: FontWeight.w700, spacing: -0.2),
        titleMedium: style(size: 15, weight: FontWeight.w600),
        titleSmall: style(size: 14, weight: FontWeight.w600),
        bodyLarge: style(size: 15),
        bodyMedium: style(size: 14),
        bodySmall: style(size: 12.5),
        labelLarge: style(size: 14, weight: FontWeight.w600),
        labelMedium: style(size: 12.5, weight: FontWeight.w500),
        labelSmall: style(size: 11.5, weight: FontWeight.w500),
      )
      .apply(bodyColor: p.text, displayColor: p.text);
  final buttonShape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(10));
  final buttonText = style(size: 14.5, weight: FontWeight.w600);
  return ThemeData(
    colorScheme: scheme,
    textTheme: text,
    fontFamily: fontFamily,
    fontFamilyFallback: fontFamilyFallback,
    scaffoldBackgroundColor: p.bg,
    canvasColor: p.bg,
    dividerColor: p.border,
    dividerTheme: DividerThemeData(color: p.border, thickness: 1, space: 1),
    appBarTheme: AppBarTheme(
      backgroundColor: p.bg,
      foregroundColor: p.text,
      surfaceTintColor: Colors.transparent,
      scrolledUnderElevation: 0,
      elevation: 0,
      centerTitle: false,
      shape: Border(bottom: BorderSide(color: p.border)),
      titleTextStyle: style(size: 19, weight: FontWeight.w700, color: p.text, spacing: -0.2),
    ),
    drawerTheme: DrawerThemeData(
      backgroundColor: p.surface,
      surfaceTintColor: Colors.transparent,
      width: 288,
      shape: const RoundedRectangleBorder(),
    ),
    cardTheme: CardThemeData(
      color: p.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(radiusLg), side: BorderSide(color: p.border)),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(64, 42),
        padding: const EdgeInsets.symmetric(horizontal: 16),
        shape: buttonShape,
        textStyle: buttonText,
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(64, 42),
        padding: const EdgeInsets.symmetric(horizontal: 14),
        shape: buttonShape,
        side: BorderSide(color: p.borderStrong),
        foregroundColor: p.text,
        textStyle: buttonText,
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        shape: buttonShape,
        foregroundColor: p.accentText,
        textStyle: style(size: 14, weight: FontWeight.w600),
      ),
    ),
    floatingActionButtonTheme: FloatingActionButtonThemeData(
      backgroundColor: p.accent,
      foregroundColor: dark ? const Color(0xFF14143A) : Colors.white,
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(radiusLg)),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: SegmentedButton.styleFrom(
        backgroundColor: p.surface2,
        selectedBackgroundColor: p.surface,
        selectedForegroundColor: p.text,
        foregroundColor: p.text2,
        side: BorderSide(color: p.border),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(radiusSm)),
        textStyle: style(size: 13, weight: FontWeight.w600),
        visualDensity: VisualDensity.compact,
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: p.surface,
      hintStyle: style(size: 14, color: p.text3),
      prefixIconColor: p.text3,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(radius), borderSide: BorderSide(color: p.border)),
      enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(radius), borderSide: BorderSide(color: p.border)),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(radius),
        borderSide: BorderSide(color: p.accent, width: 1.5),
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      isDense: true,
    ),
    listTileTheme: ListTileThemeData(
      iconColor: p.text2,
      titleTextStyle: style(size: 15, weight: FontWeight.w500, color: p.text),
      subtitleTextStyle: style(size: 13, color: p.text2),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: p.surface,
      surfaceTintColor: Colors.transparent,
      showDragHandle: true,
      dragHandleColor: p.borderStrong,
      shape: RoundedRectangleBorder(
        borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
        side: BorderSide(color: p.border),
      ),
    ),
    popupMenuTheme: PopupMenuThemeData(
      textStyle: style(size: 14, color: p.text),
      color: p.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 8,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(radius), side: BorderSide(color: p.border)),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: p.surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(radiusLg), side: BorderSide(color: p.border)),
      titleTextStyle: style(size: 18, weight: FontWeight.w700, color: p.text),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: dark ? p.surface3 : p.text,
      contentTextStyle: style(size: 14, color: dark ? p.text : p.bg),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(radius)),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: p.surface,
      labelStyle: style(size: 13, weight: FontWeight.w500, color: p.text),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
      side: BorderSide(color: p.border),
    ),
    badgeTheme: BadgeThemeData(backgroundColor: p.accent, textColor: dark ? const Color(0xFF14143A) : Colors.white),
    splashFactory: InkSparkle.splashFactory,
  );
}
