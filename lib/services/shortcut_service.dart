import 'package:flutter/services.dart';

/// Talks to MainActivity for the home-screen "新增血压" shortcut and the
/// CSV file picker (used to migrate data exported from the old version).
class ShortcutService {
  ShortcutService._();

  static const MethodChannel _channel = MethodChannel(
    'my_blood_pressure/shortcut',
  );

  /// Called when the shortcut is tapped while the app is already running.
  static void setOpenAddHandler(void Function() handler) {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'openAddRecord') handler();
      return null;
    });
  }

  /// True when the app was cold-started from the shortcut.
  static Future<bool> consumeInitialOpenAdd() async {
    try {
      return await _channel.invokeMethod<bool>('consumeInitialOpenAdd') ??
          false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// Ask the launcher to pin the shortcut to the home screen.
  /// Returns false when the launcher does not support pinning; the user can
  /// still long-press the app icon and drag out “新增血压”.
  static Future<bool> requestPinShortcut() async {
    try {
      return await _channel.invokeMethod<bool>('requestPinShortcut') ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// Pick a CSV file and return its text content, or null if cancelled.
  static Future<String?> pickCsvFile() async {
    return _channel.invokeMethod<String>('pickCsvFile');
  }
}
