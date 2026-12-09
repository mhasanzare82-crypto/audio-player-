import 'package:flutter/material.dart';

class AppColorPalette {
  static const String preferenceKey = 'app_color_palette_v1';

  static const Map<String, Color> themeSeeds = {
    'teal': Color(0xFF16A6A0),
    'blue': Color(0xFF2878D0),
    'purple': Color(0xFF8764D8),
    'green': Color(0xFF39865A),
    'amber': Color(0xFFD28A22),
    'rose': Color(0xFFC65D78),
    'slate': Color(0xFF718096),
  };

  static const List<({String id, String title, String group})> settings = [
    (id: 'primary', title: 'رنگ اصلی', group: 'رنگ‌های اصلی'),
    (id: 'secondary', title: 'رنگ فرعی', group: 'رنگ‌های اصلی'),
    (id: 'tertiary', title: 'رنگ سوم', group: 'رنگ‌های اصلی'),
    (id: 'onPrimary', title: 'متن و آیکون روی رنگ اصلی', group: 'متن روی رنگ‌ها'),
    (id: 'onSecondary', title: 'متن و آیکون روی رنگ فرعی', group: 'متن روی رنگ‌ها'),
    (id: 'onTertiary', title: 'متن و آیکون روی رنگ سوم', group: 'متن روی رنگ‌ها'),
    (id: 'onError', title: 'متن و آیکون روی خطا', group: 'متن روی رنگ‌ها'),
    (id: 'background', title: 'پس‌زمینه برنامه', group: 'سطوح و پس‌زمینه'),
    (id: 'appBar', title: 'نوار بالای برنامه', group: 'سطوح و پس‌زمینه'),
    (id: 'surface', title: 'سطح پنجره‌ها و منوها', group: 'سطوح و پس‌زمینه'),
    (id: 'card', title: 'کارت‌ها و پنل‌ها', group: 'سطوح و پس‌زمینه'),
    (id: 'input', title: 'زمینه ورودی‌ها', group: 'سطوح و پس‌زمینه'),
    (id: 'text', title: 'متن اصلی', group: 'متن و جزئیات'),
    (id: 'secondaryText', title: 'متن فرعی', group: 'متن و جزئیات'),
    (id: 'outline', title: 'خطوط و جداکننده‌ها', group: 'متن و جزئیات'),
    (id: 'error', title: 'خطا و هشدارهای منفی', group: 'متن و جزئیات'),
  ];

  static final Map<String, Map<String, int>> _defaultsCache = {};

  static Map<String, int> defaults(bool isDark, {String themeId = 'teal'}) {
    final cacheKey = '${isDark ? 'dark' : 'light'}_$themeId';
    return _defaultsCache.putIfAbsent(cacheKey, () {
      final brightness = isDark ? Brightness.dark : Brightness.light;
      final seed = themeSeeds[themeId] ?? themeSeeds['teal']!;
      final scheme = ColorScheme.fromSeed(
        seedColor: seed,
        brightness: brightness,
      );
      return Map<String, int>.unmodifiable(<String, int>{
      'primary': scheme.primary.toARGB32(),
      'secondary': scheme.secondary.toARGB32(),
      'tertiary': scheme.tertiary.toARGB32(),
      'onPrimary': scheme.onPrimary.toARGB32(),
      'onSecondary': scheme.onSecondary.toARGB32(),
      'onTertiary': scheme.onTertiary.toARGB32(),
      'onError': scheme.onError.toARGB32(),
      'background': (isDark
              ? Color.alphaBlend(
                  const Color(0xFF101820).withValues(alpha: 0.88),
                  scheme.surface,
                )
              : scheme.surface)
          .toARGB32(),
      'appBar': scheme.surface.toARGB32(),
      'surface': scheme.surface.toARGB32(),
      'card': (isDark ? scheme.surfaceContainerHigh : scheme.surfaceContainerLowest)
          .toARGB32(),
      'input': scheme.surfaceContainerHighest.toARGB32(),
      'text': scheme.onSurface.toARGB32(),
      'secondaryText': scheme.onSurfaceVariant.toARGB32(),
      'outline': scheme.outline.toARGB32(),
      'error': scheme.error.toARGB32(),
      });
    });
  }

  static String storageKey(bool isDark, String colorId) =>
      '${isDark ? 'dark' : 'light'}_$colorId';

  static Color color(
    Map<String, int> values,
    bool isDark,
    String colorId, {
    String themeId = 'teal',
  }) {
    final fallback = defaults(isDark, themeId: themeId)[colorId]!;
    return Color(values[storageKey(isDark, colorId)] ?? fallback);
  }

  static Map<String, int> parse(Object? raw) {
    if (raw is! Map) return <String, int>{};
    final result = <String, int>{};
    for (final entry in raw.entries) {
      if (entry.key is String && entry.value is num) {
        result[entry.key as String] = (entry.value as num).toInt();
      }
    }
    return result;
  }
}
