// ignore_for_file: deprecated_member_use
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'screens/home_screen.dart';
import 'theme/app_color_palette.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const AudioPlayerApp());
}

class AudioPlayerApp extends StatefulWidget {
  const AudioPlayerApp({super.key});

  @override
  State<AudioPlayerApp> createState() => _AudioPlayerAppState();
}

class _AudioPlayerAppState extends State<AudioPlayerApp> {
  bool _isDark = true;
  String _selectedTheme = 'teal';
  Map<String, int> _colorOverrides = <String, int>{};

  @override
  void initState() {
    super.initState();
    _loadTheme();
  }

  Future<void> _loadTheme() async {
    final prefs = await SharedPreferences.getInstance();
    final savedColors = prefs.getString(AppColorPalette.preferenceKey);
    Map<String, int> restoredColors = <String, int>{};
    if (savedColors != null) {
      try {
        restoredColors = AppColorPalette.parse(jsonDecode(savedColors));
      } catch (_) {
        restoredColors = <String, int>{};
      }
    }
    if (!mounted) return;
    setState(() {
      _isDark = prefs.getBool('is_dark_theme') ?? true;
      _selectedTheme = AppColorPalette.themeSeeds.containsKey(
        prefs.getString('selected_theme_v1'),
      )
          ? prefs.getString('selected_theme_v1')!
          : 'teal';
      _colorOverrides = restoredColors;
    });
  }

  Future<void> _toggleTheme() async {
    final next = !_isDark;
    setState(() => _isDark = next);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('is_dark_theme', next);
  }

  Future<void> _selectTheme(String themeId) async {
    if (!AppColorPalette.themeSeeds.containsKey(themeId)) return;
    setState(() => _selectedTheme = themeId);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('selected_theme_v1', themeId);
  }

  Future<void> _updateColorOverrides(Map<String, int> colors) async {
    final next = Map<String, int>.from(colors);
    setState(() => _colorOverrides = next);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(AppColorPalette.preferenceKey, jsonEncode(next));
  }

  ThemeData _theme(Brightness brightness) {
    final isDark = brightness == Brightness.dark;
    final primary = AppColorPalette.color(
      _colorOverrides,
      isDark,
      'primary',
      themeId: _selectedTheme,
    );
    final baseScheme = ColorScheme.fromSeed(
      seedColor: primary,
      brightness: brightness,
    );
    final scheme = baseScheme.copyWith(
      primary: primary,
      secondary: AppColorPalette.color(_colorOverrides, isDark, 'secondary', themeId: _selectedTheme),
      tertiary: AppColorPalette.color(_colorOverrides, isDark, 'tertiary', themeId: _selectedTheme),
      onPrimary: AppColorPalette.color(_colorOverrides, isDark, 'onPrimary', themeId: _selectedTheme),
      onSecondary: AppColorPalette.color(_colorOverrides, isDark, 'onSecondary', themeId: _selectedTheme),
      onTertiary: AppColorPalette.color(_colorOverrides, isDark, 'onTertiary', themeId: _selectedTheme),
      onError: AppColorPalette.color(_colorOverrides, isDark, 'onError', themeId: _selectedTheme),
      surface: AppColorPalette.color(_colorOverrides, isDark, 'surface', themeId: _selectedTheme),
      surfaceContainerLowest: AppColorPalette.color(_colorOverrides, isDark, 'card', themeId: _selectedTheme),
      surfaceContainerLow: AppColorPalette.color(_colorOverrides, isDark, 'background', themeId: _selectedTheme),
      surfaceContainer: AppColorPalette.color(_colorOverrides, isDark, 'surface', themeId: _selectedTheme),
      surfaceContainerHigh: AppColorPalette.color(_colorOverrides, isDark, 'card', themeId: _selectedTheme),
      surfaceContainerHighest: AppColorPalette.color(_colorOverrides, isDark, 'input', themeId: _selectedTheme),
      onSurface: AppColorPalette.color(_colorOverrides, isDark, 'text', themeId: _selectedTheme),
      onSurfaceVariant:
          AppColorPalette.color(_colorOverrides, isDark, 'secondaryText', themeId: _selectedTheme),
      outline: AppColorPalette.color(_colorOverrides, isDark, 'outline', themeId: _selectedTheme),
      outlineVariant:
          AppColorPalette.color(_colorOverrides, isDark, 'outline', themeId: _selectedTheme),
      error: AppColorPalette.color(_colorOverrides, isDark, 'error', themeId: _selectedTheme),
    );

    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor:
          AppColorPalette.color(_colorOverrides, isDark, 'background', themeId: _selectedTheme),
      appBarTheme: AppBarTheme(
        backgroundColor:
            AppColorPalette.color(_colorOverrides, isDark, 'appBar', themeId: _selectedTheme),
        centerTitle: true,
        elevation: 0,
      ),
      cardTheme: CardThemeData(
        elevation: 0,
        color: AppColorPalette.color(_colorOverrides, isDark, 'card', themeId: _selectedTheme),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: AppColorPalette.color(_colorOverrides, isDark, 'input', themeId: _selectedTheme),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide.none,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'پلیر صوتی',
      theme: _theme(Brightness.light),
      darkTheme: _theme(Brightness.dark),
      themeMode: _isDark ? ThemeMode.dark : ThemeMode.light,
      home: HomeScreen(
        isDark: _isDark,
        themeId: _selectedTheme,
        onToggleTheme: _toggleTheme,
        onSelectTheme: _selectTheme,
        colorOverrides: _colorOverrides,
        onColorOverridesChanged: _updateColorOverrides,
      ),
    );
  }
}
