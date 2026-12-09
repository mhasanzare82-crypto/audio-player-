import 'package:flutter/material.dart';

class AppColorPalette {
  static const String preferenceKey = 'app_color_palette_v1';

  static const List<({String id, String title, String group})> settings = [
    (id: 'primary', title: 'رنگ اصلی', group: 'رنگ‌های اصلی'),
    (id: 'secondary', title: 'رنگ فرعی', group: 'رنگ‌های اصلی'),
    (id: 'tertiary', title: 'رنگ سوم', group: 'رنگ‌های اصلی'),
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

  static const Map<String, int> _darkDefaults = {
    'primary': 0xFF16A6A0,
    'secondary': 0xFF80CBC4,
    'tertiary': 0xFFB39DDB,
    'background': 0xFF101820,
    'appBar': 0xFF18232C,
    'surface': 0xFF1B2731,
    'card': 0xFF202E39,
    'input': 0xFF293844,
    'text': 0xFFE7EDF2,
    'secondaryText': 0xFFABB8C3,
    'outline': 0xFF596975,
    'error': 0xFFCF6679,
  };

  static const Map<String, int> _lightDefaults = {
    'primary': 0xFF087F79,
    'secondary': 0xFF356B67,
    'tertiary': 0xFF6750A4,
    'background': 0xFFF4F7F9,
    'appBar': 0xFFF7FAFC,
    'surface': 0xFFFFFFFF,
    'card': 0xFFFFFFFF,
    'input': 0xFFEDF2F6,
    'text': 0xFF17212B,
    'secondaryText': 0xFF596773,
    'outline': 0xFF778590,
    'error': 0xFFB3261E,
  };

  static Map<String, int> defaults(bool isDark) =>
      Map<String, int>.unmodifiable(isDark ? _darkDefaults : _lightDefaults);

  static String storageKey(bool isDark, String colorId) =>
      '${isDark ? 'dark' : 'light'}_$colorId';

  static Color color(
    Map<String, int> values,
    bool isDark,
    String colorId,
  ) {
    final fallback = (isDark ? _darkDefaults : _lightDefaults)[colorId]!;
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
