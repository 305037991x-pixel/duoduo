import 'package:flutter/material.dart';
import '../constants/app_colors.dart';

class AppTheme {
  static ThemeData get lightTheme => build(Brightness.light);
  static ThemeData get darkTheme => build(Brightness.dark);
  static ThemeData build(Brightness brightness) {
    final dark = brightness == Brightness.dark;
    final scheme =
        ColorScheme.fromSeed(seedColor: AppColors.green, brightness: brightness)
            .copyWith(
                secondary: AppColors.blue,
                surface: dark ? const Color(0xff202521) : Colors.white);
    final bg = dark ? const Color(0xff141816) : const Color(0xfff7f8fa);
    return ThemeData(
        useMaterial3: true,
        colorScheme: scheme,
        scaffoldBackgroundColor: bg,
        appBarTheme: AppBarTheme(
            backgroundColor: bg,
            centerTitle: false,
            titleTextStyle: TextStyle(
                color: scheme.onSurface,
                fontWeight: FontWeight.w800,
                fontSize: 23)),
        cardTheme: CardThemeData(
            color: scheme.surface,
            elevation: 0,
            margin: const EdgeInsets.only(bottom: 12),
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(18),
                side: BorderSide(color: scheme.outlineVariant))),
        inputDecorationTheme: const InputDecorationTheme(
            border: OutlineInputBorder(
                borderRadius: BorderRadius.all(Radius.circular(14)))),
        filledButtonTheme: FilledButtonThemeData(
            style: FilledButton.styleFrom(
                minimumSize: const Size(64, 48),
                textStyle: const TextStyle(
                    fontWeight: FontWeight.bold, fontSize: 16))));
  }
}
