import 'dart:async';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:bird_core/bird_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:rubisco_browser/features/windows/browser_shell.dart';

/// Opens what the system asks this app to open: the links of other apps, once
/// the app is a browser the system sends them to, and the pages of the disk it
/// is the app for.
///
/// What comes is not trusted: it is opened as an address typed in by hand
/// would be, and only if it is a web address or a file.
class ExternalLinks {
  ExternalLinks._();

  static final ExternalLinks instance = ExternalLinks._();

  static const MethodChannel _channel = MethodChannel('rubisco/platform');

  ProviderContainer? _container;
  DateTime _startedAt = DateTime.now();

  /// Starts opening what comes, in the tabs of [container]'s windows, and opens
  /// what came before this was called.
  Future<void> start(ProviderContainer container) async {
    if (_container != null) return;
    _container = container;
    _startedAt = DateTime.now();

    if (Platform.isLinux) {
      _startLinux();
      return;
    }
    if (!Platform.isAndroid && !Platform.isMacOS && !Platform.isWindows) {
      return;
    }

    _channel.setMethodCallHandler((call) async {
      if (call.method == 'openUrl') _open(call.arguments as String?);
    });
    try {
      // From here on the system tells the app of links as they come.
      final pending =
          await _channel.invokeListMethod<String>('takePendingUrls') ??
          const [];
      pending.forEach(_open);
    } on MissingPluginException catch (error) {
      debugPrint('This build takes no links from the system: $error');
    } on PlatformException catch (error) {
      debugPrint('The links waiting for the app could not be taken: $error');
    }
  }

  // On Linux the runner is one instance, which has the command lines of every
  // start of the app, and gives the addresses in them to Dart.
  void _startLinux() {
    try {
      final library = DynamicLibrary.process();
      final setCallback = library
          .lookupFunction<
            Void Function(
              Pointer<NativeFunction<Void Function(Pointer<Utf8>)>>,
            ),
            void Function(Pointer<NativeFunction<Void Function(Pointer<Utf8>)>>)
          >('rubisco_set_open_url_callback');
      final takePending = library
          .lookupFunction<Pointer<Utf8> Function(), Pointer<Utf8> Function()>(
            'rubisco_take_pending_urls',
          );

      final callback = NativeCallable<Void Function(Pointer<Utf8>)>.listener(
        _onLinuxUrl,
      );
      // The callback is for as long as the app is, and keeps nothing alive.
      callback.keepIsolateAlive = false;
      setCallback(callback.nativeFunction);

      final waiting = takePending();
      if (waiting != nullptr) {
        final lines = waiting.toDartString();
        malloc.free(waiting);
        lines.split('\n').where((line) => line.isNotEmpty).forEach(_open);
      }
    } on ArgumentError catch (error) {
      debugPrint('This build takes no links from the system: $error');
    }
  }

  void _onLinuxUrl(Pointer<Utf8> url) {
    final text = url.toDartString();
    malloc.free(url);
    _open(text);
  }

  /// Whether [text] is something that may be opened for another app: a web
  /// address, or a file.
  static bool isOpenable(String? text) {
    if (text == null) return false;
    final uri = Uri.tryParse(text.trim());
    if (uri == null) return false;
    final scheme = uri.scheme.toLowerCase();
    if (scheme == 'http' || scheme == 'https') return uri.host.isNotEmpty;
    return scheme == 'file' && !Platform.isAndroid;
  }

  void _open(String? text) {
    final container = _container;
    if (container == null || !isOpenable(text)) return;
    final url = text!.trim();
    final shell = container.read(browserShellProvider);

    // An app started to open a link has the link, not a new tab with the link
    // in another.
    if (DateTime.now().difference(_startedAt) < const Duration(seconds: 6)) {
      final tabs = [
        for (final window in container.read(browserSessionProvider).windows)
          ...window.tabIds,
      ];
      final only = tabs.length == 1 ? shell.controllerFor(tabs.single) : null;
      if (only != null && only.isOnNewTabPage) {
        only.navigate(url);
        return;
      }
    }
    shell.openTab(url: url);
  }
}
