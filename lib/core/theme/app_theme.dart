import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import 'app_colors.dart';

class AppTheme {
  // Brand Colors: Professional Blue, Slate, and Emerald
  static const Color primaryBase = Color(0xFF0066FF);
  static const Color primaryLight = Color(0xFFE3F2FD);
  static const Color accentEmerald = Color(0xFF00BFA6);
  static const Color warningGold = Color(0xFFFFB300);

  static const Color surfaceLight = Color(0xFFF8F9FD);
  static const Color surfaceDark = Color(0xFF0A0C16);

  static const Color cardLight = Colors.white;
  static const Color cardDark = Color(0xFF16182D);

  static final _controlShape = RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(16),
  );
  static const _buttonSize = Size(64, 48);
  static const _buttonPadding = EdgeInsets.symmetric(
    horizontal: 24,
    vertical: 12,
  );

  // Outline of form fields and secondary buttons, at least 3:1.
  static const _outlineLight = Color(0xFF8A8A8A);
  static const _outlineDark = Color(0xFF7A7A7A);

  /// Every form field: tinted, with an outline that stands out at 3:1.
  static InputDecorationThemeData _inputTheme(Color outline) {
    OutlineInputBorder border(Color color, [double width = 1]) =>
        OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: color, width: width),
        );
    return InputDecorationThemeData(
      filled: true,
      fillColor: primaryBase.withValues(alpha: 0.04),
      border: border(outline),
      enabledBorder: border(outline),
      focusedBorder: border(primaryBase, 2),
    );
  }

  /// The main action of a page or dialog.
  static final _elevatedButtonTheme = ElevatedButtonThemeData(
    style: ElevatedButton.styleFrom(
      backgroundColor: primaryBase,
      foregroundColor: Colors.white,
      elevation: 0,
      minimumSize: _buttonSize,
      padding: _buttonPadding,
      shape: _controlShape,
    ),
  );

  // Without colours, which would also apply to the tonal buttons.
  static final _filledButtonTheme = FilledButtonThemeData(
    style: FilledButton.styleFrom(
      minimumSize: _buttonSize,
      padding: _buttonPadding,
      shape: _controlShape,
    ),
  );

  /// Everything next to the main action.
  static OutlinedButtonThemeData _outlinedButtonTheme(
    Color text,
    Color outline,
  ) => OutlinedButtonThemeData(
    style: OutlinedButton.styleFrom(
      foregroundColor: text,
      side: BorderSide(color: outline),
      minimumSize: _buttonSize,
      padding: _buttonPadding,
      shape: _controlShape,
    ),
  );

  /// Switched off, thumb and outline would take the outline colour, which is
  /// too faint here to tell them from the track.
  static SwitchThemeData _switchTheme(Color off) {
    final color = WidgetStateProperty.resolveWith<Color?>(
      (states) =>
          states.contains(WidgetState.selected) ||
              states.contains(WidgetState.disabled)
          ? null
          : off,
    );
    return SwitchThemeData(thumbColor: color, trackOutlineColor: color);
  }

  static ThemeData lightTheme = ThemeData(
    useMaterial3: true,
    extensions: const [AppStatusColors.light],
    colorScheme: ColorScheme.fromSeed(
      seedColor: primaryBase,
      brightness: Brightness.light,
      primary: primaryBase,
      onPrimary: Colors.white,
      secondary: const Color(0xFF4F7396),
      onSecondary: Colors.white,
      tertiary: accentEmerald,
      // Emerald is a light colour: white on it is 2.3:1, black 9:1. The dark
      // theme already got this right; the light one claimed white was legible
      // on the timer's play button and the syringe bar.
      onTertiary: Colors.black,
      // Red 700: 4.9:1 on white, so error text passes WCAG AA at body size
      // (the previous E53935 managed 4.1:1).
      error: const Color(0xFFD32F2F),
      onError: Colors.white,
      surface: surfaceLight,
      onSurface: const Color(0xFF1A1A1A),
      onSurfaceVariant: const Color(0xFF5A5A5A),
      outline: const Color(0xFFE0E0E0),
    ),
    textTheme: GoogleFonts.outfitTextTheme().copyWith(
      bodyLarge: GoogleFonts.outfit(color: const Color(0xFF1A1A1A)),
      bodyMedium: GoogleFonts.outfit(color: const Color(0xFF1A1A1A)),
      titleLarge: GoogleFonts.outfit(
        color: const Color(0xFF1A1A1A),
        fontWeight: FontWeight.bold,
      ),
    ),
    // Text buttons ("Cancel", "Undo") are the one place the brand blue is
    // used as small text. On the tinted dialog surface #0066FF only reaches
    // ~3.9:1, so text buttons use a darker shade that clears WCAG AA.
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(foregroundColor: const Color(0xFF0052CC)),
    ),
    dialogTheme: const DialogThemeData(backgroundColor: cardLight),
    appBarTheme: AppBarTheme(
      backgroundColor: Colors.transparent,
      foregroundColor: const Color(0xFF1A1A1A),
      elevation: 0,
      // Left, like the large bars, so that every page starts at one edge.
      centerTitle: false,
      titleTextStyle: GoogleFonts.outfit(
        fontSize: 24,
        fontWeight: FontWeight.w700,
        color: const Color(0xFF1A1A1A),
      ),
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      shadowColor: primaryBase.withValues(alpha: 0.05),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(28),
        side: BorderSide(color: Colors.grey.withValues(alpha: 0.1)),
      ),
      color: Colors.transparent,
    ),
    floatingActionButtonTheme: FloatingActionButtonThemeData(
      backgroundColor: primaryBase,
      foregroundColor: Colors.white,
      elevation: 4,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: Colors.transparent,
      indicatorColor: primaryBase.withValues(alpha: 0.1),
      indicatorShape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
      ),
      labelTextStyle: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) {
          return GoogleFonts.outfit(
            fontSize: 12,
            fontWeight: FontWeight.w700,
            color: primaryBase,
          );
        }
        return GoogleFonts.outfit(
          fontSize: 12,
          fontWeight: FontWeight.w500,
          color: const Color(0xFF5A5A5A),
        );
      }),
      iconTheme: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) {
          return const IconThemeData(color: primaryBase, size: 28);
        }
        return const IconThemeData(color: Color(0xFF5A5A5A), size: 24);
      }),
    ),
    inputDecorationTheme: _inputTheme(_outlineLight),
    elevatedButtonTheme: _elevatedButtonTheme,
    filledButtonTheme: _filledButtonTheme,
    outlinedButtonTheme: _outlinedButtonTheme(
      const Color(0xFF0052CC),
      _outlineLight,
    ),
    switchTheme: _switchTheme(const Color(0xFF5A5A5A)),
    dividerTheme: DividerThemeData(
      color: primaryBase.withValues(alpha: 0.1),
      thickness: 1,
    ),
  );

  static ThemeData darkTheme = ThemeData(
    useMaterial3: true,
    extensions: const [AppStatusColors.dark],
    colorScheme: ColorScheme.fromSeed(
      seedColor: primaryBase,
      brightness: Brightness.dark,
      primary: primaryBase,
      onPrimary: Colors.white,
      secondary: const Color(0xFF8DA9C4),
      onSecondary: Colors.black,
      tertiary: accentEmerald,
      onTertiary: Colors.black,
      error: const Color(0xFFFF5252),
      onError: Colors.black,
      surface: surfaceDark,
      onSurface: Colors.white,
      onSurfaceVariant: const Color(0xFFB0B0B0),
      outline: const Color(0xFF2C2C2C),
    ),
    textTheme: GoogleFonts.outfitTextTheme(ThemeData.dark().textTheme).copyWith(
      bodyLarge: GoogleFonts.outfit(color: Colors.white),
      bodyMedium: GoogleFonts.outfit(color: Colors.white),
      titleLarge: GoogleFonts.outfit(
        color: Colors.white,
        fontWeight: FontWeight.bold,
      ),
    ),
    // Same reasoning as the light theme: #0066FF as small text on the dark
    // surface is ~3.3:1; the lighter tint clears WCAG AA.
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(foregroundColor: const Color(0xFF8AB4FF)),
    ),
    dialogTheme: const DialogThemeData(backgroundColor: cardDark),
    appBarTheme: AppBarTheme(
      backgroundColor: Colors.transparent,
      foregroundColor: Colors.white,
      elevation: 0,
      centerTitle: false,
      titleTextStyle: GoogleFonts.outfit(
        fontSize: 24,
        fontWeight: FontWeight.w700,
        color: Colors.white,
      ),
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      shadowColor: Colors.black.withValues(alpha: 0.3),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(28),
        side: BorderSide(color: Colors.white.withValues(alpha: 0.08)),
      ),
      color: Colors.transparent,
    ),
    floatingActionButtonTheme: FloatingActionButtonThemeData(
      backgroundColor: primaryBase,
      foregroundColor: Colors.white,
      elevation: 4,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: Colors.transparent,
      indicatorColor: primaryBase.withValues(alpha: 0.2),
      indicatorShape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
      ),
      labelTextStyle: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) {
          return GoogleFonts.outfit(
            fontSize: 12,
            fontWeight: FontWeight.w700,
            color: Colors.white,
          );
        }
        return GoogleFonts.outfit(
          fontSize: 12,
          fontWeight: FontWeight.w500,
          color: const Color(0xFFB0B0B0),
        );
      }),
      iconTheme: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) {
          return const IconThemeData(color: Colors.white, size: 28);
        }
        return const IconThemeData(color: Color(0xFFB0B0B0), size: 24);
      }),
    ),
    inputDecorationTheme: _inputTheme(_outlineDark),
    elevatedButtonTheme: _elevatedButtonTheme,
    filledButtonTheme: _filledButtonTheme,
    outlinedButtonTheme: _outlinedButtonTheme(
      const Color(0xFF8AB4FF),
      _outlineDark,
    ),
    switchTheme: _switchTheme(const Color(0xFFB0B0B0)),
    dividerTheme: DividerThemeData(
      color: Colors.white.withValues(alpha: 0.1),
      thickness: 1,
    ),
  );
}
