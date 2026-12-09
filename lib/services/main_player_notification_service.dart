import 'package:flutter/services.dart';

class MainPlayerNotificationService {
  static const MethodChannel _channel =
      MethodChannel('com.mhasanzare82.audioplayer/main_player_notification');
  static Future<void> Function(String action)? _actionHandler;
  static bool _handlerRegistered = false;

  static void configure(Future<void> Function(String action) handler) {
    _actionHandler = handler;
    if (!_handlerRegistered) {
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'playerAction' && call.arguments is String) {
          await _actionHandler?.call(call.arguments as String);
        }
      });
      _handlerRegistered = true;
    }
    _channel.invokeMethod<void>('ready').catchError((_) {});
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
