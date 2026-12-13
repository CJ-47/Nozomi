import 'package:flutter/material.dart';

@immutable
class AppThemeColors extends ThemeExtension<AppThemeColors> {
  final Color scaffoldBackground;
  final Color panelBackground;
  final Color panelBorder;
  final Color elevatedSurface;
  final Color bottomBarBackground;
  final Color accent;
  final Color accentForeground;
  final Color textPrimary;
  final Color textSecondary;
  final Color textMuted;
  final Color divider;
  final Color tileSelectedBackground;
  final Color inputFill;
  final Color dialogBackground;
  final Color scrubberActive;
  final Color scrubberInactive;
  final Color lyricsActive;
  final Color lyricsPast;
  final Color lyricsUpcoming;
  final Color lyricsUnsynced;
  final Color lyricsBannerBackground;
  final bool isDark;

  const AppThemeColors({
    required this.scaffoldBackground,
    required this.panelBackground,
    required this.panelBorder,
    required this.elevatedSurface,
    required this.bottomBarBackground,
    required this.accent,
    required this.accentForeground,
    required this.textPrimary,
    required this.textSecondary,
    required this.textMuted,
    required this.divider,
    required this.tileSelectedBackground,
    required this.inputFill,
    required this.dialogBackground,
    required this.scrubberActive,
    required this.scrubberInactive,
    required this.lyricsActive,
    required this.lyricsPast,
    required this.lyricsUpcoming,
    required this.lyricsUnsynced,
    required this.lyricsBannerBackground,
    required this.isDark,
  });

  /// Pure Black AMOLED Dark Palette
  static const dark = AppThemeColors(
    scaffoldBackground: Color(0xFF000000),
    panelBackground: Color(0xFF000000),
    panelBorder: Color(0xFF1A1A1A),
    elevatedSurface: Color(0xFF121212),
    bottomBarBackground: Color(0xFF000000),
    accent: Color(0xFF1DB954),
    accentForeground: Color(0xFF000000),
    textPrimary: Color(0xFFFFFFFF),
    textSecondary: Color(0xB3FFFFFF),
    textMuted: Color(0x8AFFFFFF),
    divider: Color(0x1FFFFFFF),
    tileSelectedBackground: Color(0x17FFFFFF),
    inputFill: Color(0x14FFFFFF),
    dialogBackground: Color(0xFF121212),
    scrubberActive: Color(0xFFFFFFFF),
    scrubberInactive: Color(0x3DFFFFFF),
    lyricsActive: Color(0xFFFFFFFF),
    lyricsPast: Color(0x4DFFFFFF),
    lyricsUpcoming: Color(0x8CFFFFFF),
    lyricsUnsynced: Color(0xE0FFFFFF),
    lyricsBannerBackground: Color(0x42000000),
    isDark: true,
  );

  /// Azure Light Palette
  static const light = AppThemeColors(
    scaffoldBackground: Color(0xFFE3F0FF),
    panelBackground: Color(0xFFF3F8FF),
    panelBorder: Color(0xFFC5DDF8),
    elevatedSurface: Color(0xFFDAEBFD),
    bottomBarBackground: Color(0xFFEAF3FF),
    accent: Color(0xFF007FFF),
    accentForeground: Color(0xFFFFFFFF),
    textPrimary: Color(0xFF0A2540),
    textSecondary: Color(0xFF2D4A68),
    textMuted: Color(0xFF5A7694),
    divider: Color(0xFFC6DCF5),
    tileSelectedBackground: Color(0x1F007FFF),
    inputFill: Color(0x14007FFF),
    dialogBackground: Color(0xFFF3F8FF),
    scrubberActive: Color(0xFF007FFF),
    scrubberInactive: Color(0xFFB3D1F2),
    lyricsActive: Color(0xFF005BBB),
    lyricsPast: Color(0x520A2540),
    lyricsUpcoming: Color(0x940A2540),
    lyricsUnsynced: Color(0xE00A2540),
    lyricsBannerBackground: Color(0x1A007FFF),
    isDark: false,
  );

  static AppThemeColors of(BuildContext context) {
    return Theme.of(context).extension<AppThemeColors>() ?? dark;
  }

  @override
  AppThemeColors copyWith({
    Color? scaffoldBackground,
    Color? panelBackground,
    Color? panelBorder,
    Color? elevatedSurface,
    Color? bottomBarBackground,
    Color? accent,
    Color? accentForeground,
    Color? textPrimary,
    Color? textSecondary,
    Color? textMuted,
    Color? divider,
    Color? tileSelectedBackground,
    Color? inputFill,
    Color? dialogBackground,
    Color? scrubberActive,
    Color? scrubberInactive,
    Color? lyricsActive,
    Color? lyricsPast,
    Color? lyricsUpcoming,
    Color? lyricsUnsynced,
    Color? lyricsBannerBackground,
    bool? isDark,
  }) {
    return AppThemeColors(
      scaffoldBackground: scaffoldBackground ?? this.scaffoldBackground,
      panelBackground: panelBackground ?? this.panelBackground,
      panelBorder: panelBorder ?? this.panelBorder,
      elevatedSurface: elevatedSurface ?? this.elevatedSurface,
      bottomBarBackground: bottomBarBackground ?? this.bottomBarBackground,
      accent: accent ?? this.accent,
      accentForeground: accentForeground ?? this.accentForeground,
      textPrimary: textPrimary ?? this.textPrimary,
      textSecondary: textSecondary ?? this.textSecondary,
      textMuted: textMuted ?? this.textMuted,
      divider: divider ?? this.divider,
      tileSelectedBackground:
          tileSelectedBackground ?? this.tileSelectedBackground,
      inputFill: inputFill ?? this.inputFill,
      dialogBackground: dialogBackground ?? this.dialogBackground,
      scrubberActive: scrubberActive ?? this.scrubberActive,
      scrubberInactive: scrubberInactive ?? this.scrubberInactive,
      lyricsActive: lyricsActive ?? this.lyricsActive,
      lyricsPast: lyricsPast ?? this.lyricsPast,
      lyricsUpcoming: lyricsUpcoming ?? this.lyricsUpcoming,
      lyricsUnsynced: lyricsUnsynced ?? this.lyricsUnsynced,
      lyricsBannerBackground:
          lyricsBannerBackground ?? this.lyricsBannerBackground,
      isDark: isDark ?? this.isDark,
    );
  }

  @override
  AppThemeColors lerp(covariant ThemeExtension<AppThemeColors>? other, double t) {
    if (other is! AppThemeColors) return this;
    return AppThemeColors(
      scaffoldBackground:
          Color.lerp(scaffoldBackground, other.scaffoldBackground, t)!,
      panelBackground: Color.lerp(panelBackground, other.panelBackground, t)!,
      panelBorder: Color.lerp(panelBorder, other.panelBorder, t)!,
      elevatedSurface: Color.lerp(elevatedSurface, other.elevatedSurface, t)!,
      bottomBarBackground:
          Color.lerp(bottomBarBackground, other.bottomBarBackground, t)!,
      accent: Color.lerp(accent, other.accent, t)!,
      accentForeground:
          Color.lerp(accentForeground, other.accentForeground, t)!,
      textPrimary: Color.lerp(textPrimary, other.textPrimary, t)!,
      textSecondary: Color.lerp(textSecondary, other.textSecondary, t)!,
      textMuted: Color.lerp(textMuted, other.textMuted, t)!,
      divider: Color.lerp(divider, other.divider, t)!,
      tileSelectedBackground: Color.lerp(
          tileSelectedBackground, other.tileSelectedBackground, t)!,
      inputFill: Color.lerp(inputFill, other.inputFill, t)!,
      dialogBackground:
          Color.lerp(dialogBackground, other.dialogBackground, t)!,
      scrubberActive: Color.lerp(scrubberActive, other.scrubberActive, t)!,
      scrubberInactive:
          Color.lerp(scrubberInactive, other.scrubberInactive, t)!,
      lyricsActive: Color.lerp(lyricsActive, other.lyricsActive, t)!,
      lyricsPast: Color.lerp(lyricsPast, other.lyricsPast, t)!,
      lyricsUpcoming: Color.lerp(lyricsUpcoming, other.lyricsUpcoming, t)!,
      lyricsUnsynced: Color.lerp(lyricsUnsynced, other.lyricsUnsynced, t)!,
      lyricsBannerBackground: Color.lerp(
          lyricsBannerBackground, other.lyricsBannerBackground, t)!,
      isDark: t < 0.5 ? isDark : other.isDark,
    );
  }
}

class AppTheme {
  static ThemeData get darkTheme {
    const colors = AppThemeColors.dark;
    return ThemeData.dark().copyWith(
      scaffoldBackgroundColor: colors.scaffoldBackground,
      colorScheme: ColorScheme.dark(
        primary: colors.accent,
        onPrimary: colors.accentForeground,
        surface: colors.panelBackground,
        onSurface: colors.textPrimary,
      ),
      dividerColor: colors.divider,
      extensions: const [colors],
    );
  }

  static ThemeData get lightTheme {
    const colors = AppThemeColors.light;
    return ThemeData.light().copyWith(
      scaffoldBackgroundColor: colors.scaffoldBackground,
      colorScheme: ColorScheme.light(
        primary: colors.accent,
        onPrimary: colors.accentForeground,
        surface: colors.panelBackground,
        onSurface: colors.textPrimary,
      ),
      dividerColor: colors.divider,
      extensions: const [colors],
    );
  }
}
