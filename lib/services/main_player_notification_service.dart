import 'package:flutter/services.dart';

class MainPlayerNotificationService {
  static const MethodChannel _channel =
      MethodChannel('com.mhasanzare82.audioplayer/main_player_notification');
  static Future<void> Function(String action)? _actionHandler;
  static Future<void> Function(double value)? _volumeHandler;
  static bool _handlerRegistered = false;

  static void configure(
    Future<void> Function(String action) handler,
    Future<void> Function(double value) volumeHandler,
  ) {
    _actionHandler = handler;
    _volumeHandler = volumeHandler;
    if (!_handlerRegistered) {
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'playerAction' && call.arguments is String) {
          await _actionHandler?.call(call.arguments as String);
        } else if (call.method == 'volumeChanged' && call.arguments is num) {
          final value = (call.arguments as num).toDouble().clamp(0.0, 1.0);
          await _volumeHandler?.call(value);
        }
      });
      _handlerRegistered = true;
    }
    _channel.invokeMethod<void>('ready').catchError((_) {});
  }

  static Future<void> syncVolume(double value) async {
    try {
      await _channel.invokeMethod<void>('setVolume', value.clamp(0.0, 1.0));
    } on PlatformException {
      // The native volume panel will use the last synchronized value.
    } on MissingPluginException {
      // Android-only integration.
    }
  }

  static Future<void> show() async {
    try {
      await _channel.invokeMethod<void>('show');
    } on PlatformException {
      // Notification permission may be denied.
    } on MissingPluginException {
      // Android-only integration.
    }
  }

  static Future<void> hide() async {
    try {
      await _channel.invokeMethod<void>('hide');
    } on PlatformException {
      // Ignore teardown failures.
    } on MissingPluginException {
      // Android-only integration.
    }
  }

  static Future<void> closeApp() async {
    try {
      await _channel.invokeMethod<void>('closeApp');
    } on PlatformException {
      // The app can still be closed by the system back stack.
    } on MissingPluginException {
      // Android-only integration.
    }
  }
}
