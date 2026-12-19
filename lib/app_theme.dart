import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:google_fonts/google_fonts.dart';

/// Screens read [AppPalette] directly rather than through [Theme], so a
/// widget that does not depend on the theme (for example a const card)
/// would keep the old colours after Light/Dark changes. This rebuilds
/// every widget once so they all pick up the new palette.
void rebuildAllForPalette() {
  void visit(Element element) {
    element.markNeedsBuild();
    element.visitChildren(visit);
  }

  WidgetsBinding.instance.rootElement?.visitChildren(visit);
}

abstract final class AppPalette {
  /// Set by the app shell from the active brightness before build.
  static bool darkMode = true;

  static Color get background =>
      darkMode ? const Color(0xFF000000) : const Color(0xFFF2F2F7);
  static Color get surface =>
      darkMode ? const Color(0xFF1C1C1E) : const Color(0xFFFFFFFF);
  static Color get surfaceElevated =>
      darkMode ? const Color(0xFF2C2C2E) : const Color(0xFFE5E5EA);
  static Color get surfaceMuted =>
      darkMode ? const Color(0xFF3A3A3C) : const Color(0xFFD1D1D6);
  static Color get separator =>
      darkMode ? const Color(0xFF38383A) : const Color(0xFFC6C6C8);

  static const blue = Color(0xFF0A84FF);
  static Color get blueContainer =>
      darkMode ? const Color(0xFF0A3D6D) : const Color(0xFFD6EBFF);
  // Status colours: the dark-mode values are too light on a white
  // background (about 2:1), so light mode uses deeper versions.
  static Color get cyan =>
      darkMode ? const Color(0xFF64D2FF) : const Color(0xFF0071A4);
  static Color get green =>
      darkMode ? const Color(0xFF30D158) : const Color(0xFF248A3D);
  static Color get greenContainer =>
      darkMode ? const Color(0xFF123D24) : const Color(0xFFD8F5DF);
  static Color get orange =>
      darkMode ? const Color(0xFFFF9F0A) : const Color(0xFFC93400);
  static Color get red =>
      darkMode ? const Color(0xFFFF453A) : const Color(0xFFD70015);
  static Color get redContainer =>
      darkMode ? const Color(0xFF4A1715) : const Color(0xFFFFE3E0);

  static Color get label =>
      darkMode ? const Color(0xFFFFFFFF) : const Color(0xFF000000);
  static Color get secondaryLabel =>
      darkMode ? const Color(0xFFAEAEB2) : const Color(0xFF636366);
  static Color get tertiaryLabel =>
      darkMode ? const Color(0xFF8E8E93) : const Color(0xFF8E8E93);
}

abstract final class AppSpacing {
  static const xxs = 4.0;
  static const xs = 8.0;
  static const sm = 12.0;
  static const md = 16.0;
  static const lg = 24.0;
  static const xl = 32.0;
  static const xxl = 48.0;
}

abstract final class AppRadius {
  static const small = 10.0;
  static const medium = 14.0;
  static const large = 20.0;
  static const hero = 24.0;
}

abstract final class AppMotion {
  static const fast = Duration(milliseconds: 180);
  static const standard = Duration(milliseconds: 240);
  static const curve = Curves.easeOutCubic;
}

abstract final class AppTheme {
  /// Flutter asserts that a theme's brightness matches its colour scheme,
  /// so the light theme needs a light scheme, with container text colours
  /// that read on light containers.
  static ColorScheme _scheme(Brightness brightness) {
    final dark = brightness == Brightness.dark;
    return ColorScheme(
      brightness: brightness,
      primary: AppPalette.blue,
      onPrimary: const Color(0xFFFFFFFF),
      primaryContainer: AppPalette.blueContainer,
      onPrimaryContainer: dark
          ? const Color(0xFFD9ECFF)
          : const Color(0xFF003A70),
      secondary: AppPalette.cyan,
      onSecondary: AppPalette.label,
      secondaryContainer: dark
          ? const Color(0xFF153F4C)
          : const Color(0xFFD3F1FB),
      onSecondaryContainer: dark
          ? const Color(0xFFD7F5FF)
          : const Color(0xFF003544),
      tertiary: AppPalette.green,
      onTertiary: AppPalette.background,
      tertiaryContainer: AppPalette.greenContainer,
      onTertiaryContainer: dark
          ? const Color(0xFFC8F7D4)
          : const Color(0xFF0B3D1E),
      error: AppPalette.red,
      onError: const Color(0xFFFFFFFF),
      errorContainer: AppPalette.redContainer,
      onErrorContainer: dark
          ? const Color(0xFFFFDAD7)
          : const Color(0xFF5C0F0B),
      surface: AppPalette.surface,
      onSurface: AppPalette.label,
      onSurfaceVariant: AppPalette.secondaryLabel,
      outline: AppPalette.surfaceMuted,
      outlineVariant: AppPalette.separator,
      shadow: AppPalette.background,
      scrim: AppPalette.background,
      inverseSurface: AppPalette.label,
      onInverseSurface: AppPalette.background,
      inversePrimary: dark ? const Color(0xFF0066CC) : const Color(0xFF7CC0FF),
    );
  }

  static ThemeData get dark => _buildTheme(Brightness.dark);
  static ThemeData get light => _buildTheme(Brightness.light);

  static ThemeData _buildTheme(Brightness brightness) {
    final baseTextTheme = GoogleFonts.spaceGroteskTextTheme(
      (brightness == Brightness.dark
              ? ThemeData.dark(useMaterial3: true)
              : ThemeData.light(useMaterial3: true))
          .textTheme,
    ).apply(bodyColor: AppPalette.label, displayColor: AppPalette.label);

    final outlineBorder = OutlineInputBorder(
      borderRadius: BorderRadius.circular(14),
      borderSide: BorderSide.none,
    );

    return ThemeData(
      brightness: brightness,
      useMaterial3: true,
      colorScheme: _scheme(brightness),
      scaffoldBackgroundColor: AppPalette.background,
      canvasColor: AppPalette.background,
      cardColor: AppPalette.surface,
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: {
          TargetPlatform.android: CupertinoPageTransitionsBuilder(),
          TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
          TargetPlatform.macOS: CupertinoPageTransitionsBuilder(),
          TargetPlatform.windows: FadeUpwardsPageTransitionsBuilder(),
          TargetPlatform.linux: FadeUpwardsPageTransitionsBuilder(),
          TargetPlatform.fuchsia: FadeUpwardsPageTransitionsBuilder(),
        },
      ),
      dividerColor: AppPalette.separator,
      splashColor: AppPalette.label.withValues(alpha: 0.08),
      highlightColor: AppPalette.label.withValues(alpha: 0.04),
      textTheme: baseTextTheme,
      appBarTheme: AppBarTheme(
        backgroundColor: AppPalette.background,
        foregroundColor: AppPalette.label,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        titleTextStyle: GoogleFonts.spaceGrotesk(
          fontSize: 20,
          fontWeight: FontWeight.w700,
          color: AppPalette.label,
          letterSpacing: -0.4,
        ),
      ),
      cardTheme: CardThemeData(
        color: AppPalette.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: AppPalette.separator),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: AppPalette.surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.hero),
        ),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: AppPalette.surface,
        modalBackgroundColor: AppPalette.surface,
        surfaceTintColor: Colors.transparent,
        showDragHandle: true,
        constraints: BoxConstraints(maxWidth: 640),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: AppPalette.surfaceElevated,
        labelStyle: TextStyle(color: AppPalette.secondaryLabel),
        hintStyle: TextStyle(color: AppPalette.tertiaryLabel),
        prefixIconColor: AppPalette.secondaryLabel,
        suffixIconColor: AppPalette.secondaryLabel,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.md,
          vertical: AppSpacing.md,
        ),
        border: outlineBorder,
        enabledBorder: outlineBorder,
        focusedBorder: outlineBorder.copyWith(
          borderSide: BorderSide(color: AppPalette.blue, width: 1.4),
        ),
        errorBorder: outlineBorder.copyWith(
          borderSide: BorderSide(color: AppPalette.red),
        ),
        focusedErrorBorder: outlineBorder.copyWith(
          borderSide: BorderSide(color: AppPalette.red, width: 1.4),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: AppPalette.blue,
          foregroundColor: AppPalette.label,
          disabledBackgroundColor: AppPalette.surfaceMuted,
          disabledForegroundColor: AppPalette.tertiaryLabel,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadius.medium),
          ),
          minimumSize: const Size(48, 48),
          textStyle: const TextStyle(fontWeight: FontWeight.w600),
        ),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: AppPalette.blue,
          foregroundColor: AppPalette.label,
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadius.medium),
          ),
          minimumSize: const Size(48, 48),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: AppPalette.blue,
          minimumSize: const Size(48, 48),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: AppPalette.label,
          minimumSize: const Size(48, 48),
          side: BorderSide(color: AppPalette.separator),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadius.medium),
          ),
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(
          minimumSize: const Size(48, 48),
          foregroundColor: AppPalette.secondaryLabel,
        ),
      ),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: AppPalette.blue,
        foregroundColor: AppPalette.label,
        elevation: 0,
        focusElevation: 0,
        hoverElevation: 0,
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: AppPalette.surfaceElevated,
        contentTextStyle: TextStyle(color: AppPalette.label),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.medium),
        ),
        actionTextColor: AppPalette.cyan,
      ),
      chipTheme: ChipThemeData(
        backgroundColor: AppPalette.surfaceElevated,
        selectedColor: AppPalette.blueContainer,
        disabledColor: AppPalette.surface,
        side: BorderSide(color: AppPalette.separator),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.small),
        ),
        labelStyle: TextStyle(color: AppPalette.label),
        secondaryLabelStyle: TextStyle(color: AppPalette.label),
        iconTheme: IconThemeData(color: AppPalette.secondaryLabel),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: AppPalette.surfaceElevated,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.medium),
        ),
      ),
      listTileTheme: ListTileThemeData(
        iconColor: AppPalette.secondaryLabel,
        textColor: AppPalette.label,
        minVerticalPadding: AppSpacing.sm,
        contentPadding: EdgeInsets.symmetric(horizontal: AppSpacing.md),
      ),
      progressIndicatorTheme: const ProgressIndicatorThemeData(
        color: AppPalette.blue,
      ),
      dividerTheme: DividerThemeData(
        color: AppPalette.separator,
        thickness: 0.6,
        space: 1,
      ),
    );
  }
}

/// Appearance preference: system / light / dark, persisted on device.
abstract final class ThemeController {
  static final ValueNotifier<ThemeMode> mode = ValueNotifier(ThemeMode.system);
  static const _storage = FlutterSecureStorage();
  static const _key = 'jpay_theme_mode';

  static Future<void> load() async {
    try {
      final value = await _storage.read(key: _key);
      mode.value = switch (value) {
        'light' => ThemeMode.light,
        'dark' => ThemeMode.dark,
        _ => ThemeMode.system,
      };
    } catch (_) {}
  }

  static Future<void> set(ThemeMode value) async {
    mode.value = value;
    try {
      await _storage.write(key: _key, value: value.name);
    } catch (_) {}
  }
}
