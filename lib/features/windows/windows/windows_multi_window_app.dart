// See macos/mac_window_system.dart about the experimental API.
// ignore_for_file: implementation_imports, invalid_use_of_internal_member

import 'package:bird_ui/bird_ui.dart';
import 'package:flutter/src/widgets/_window.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:rubisco_browser/features/settings/settings_controller.dart';
import 'package:rubisco_browser/features/windows/desktop_window_home.dart';
import 'package:rubisco_browser/features/windows/windows/windows_window_system.dart';
import 'package:rubisco_browser/features/windows/window_scope.dart';

/// The root of the Windows app: not a window itself, but every window there is.
class WindowsMultiWindowApp extends ConsumerWidget {
  const WindowsMultiWindowApp({required this.system, super.key});

  final WindowsWindowSystem system;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final themeMode = ref.watch(interfaceThemeModeProvider);
    return ListenableBuilder(
      listenable: system,
      builder: (context, _) => ViewCollection(
        views: [
          for (final window in system.windows)
            Window(
              key: ValueKey(window.id),
              controller: window.controller,
              // Each window has a navigator and overlays of its own, so a
              // menu or a dialog opens in the window it was asked for in.
              child: BrowserWindowScope(
                windowId: window.id,
                child: BirdApp(
                  themeMode: themeMode,
                  home: const DesktopWindowHome(),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
