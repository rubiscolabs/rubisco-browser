import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Whether the system sends the web's addresses to this app, and asking it to.
///
/// Every system has its own way: Android asks the user with a question of its
/// own, macOS likewise, Linux has no question, only a setting to change, and
/// Windows sends the user to its settings to choose.
class DefaultBrowser {
  DefaultBrowser._();

  static const MethodChannel _channel = MethodChannel('rubisco/platform');

  /// What Linux calls this app: the file that describes it.
  static const String linuxDesktopFile = 'dev.rubiscolabs.browser.desktop';

  /// Whether the system can say, and be asked, at all.
  static bool get isSupported =>
      Platform.isAndroid ||
      Platform.isMacOS ||
      Platform.isLinux ||
      Platform.isWindows;

  /// Whether this is the app the system opens web addresses with.
  static Future<bool> isDefault() async {
    try {
      if (Platform.isLinux) {
        final result = await Process.run('xdg-settings', [
          'get',
          'default-web-browser',
        ]);
        return result.exitCode == 0 &&
            result.stdout.toString().trim() == linuxDesktopFile;
      }
      if (Platform.isAndroid || Platform.isMacOS || Platform.isWindows) {
        return await _channel.invokeMethod<bool>('isDefaultBrowser') ?? false;
      }
    } on Object catch (error) {
      debugPrint('Whether this is the default browser is not known: $error');
    }
    return false;
  }

  /// Asks to be the default browser, and says whether this now is. Android and
  /// macOS put the question to the user themselves.
  static Future<bool> request() async {
    try {
      if (Platform.isLinux) {
        final result = await Process.run('xdg-settings', [
          'set',
          'default-web-browser',
          linuxDesktopFile,
        ]);
        if (result.exitCode != 0) {
          debugPrint('The default browser could not be set: ${result.stderr}');
        }
        return await isDefault();
      }
      if (Platform.isAndroid || Platform.isMacOS || Platform.isWindows) {
        return await _channel.invokeMethod<bool>('requestDefaultBrowser') ??
            false;
      }
    } on Object catch (error) {
      debugPrint('The default browser could not be asked for: $error');
    }
    return false;
  }
}
