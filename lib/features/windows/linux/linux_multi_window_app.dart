// See macos/mac_window_system.dart about the experimental API.
// ignore_for_file: implementation_imports, invalid_use_of_internal_member

import 'package:bird_ui/bird_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/src/widgets/_window.dart';
import 'package:rubisco_browser/features/settings/settings_controller.dart';
import 'package:rubisco_browser/features/windows/desktop_window_home.dart';
import 'package:rubisco_browser/features/windows/linux/linux_window_frame.dart';
import 'package:rubisco_browser/features/windows/linux/linux_window_system.dart';
import 'package:rubisco_browser/features/windows/window_scope.dart';

/// The root of the Linux app: not a window itself, but every window there is.
class LinuxMultiWindowApp extends ConsumerWidget {
  const LinuxMultiWindowApp({required this.system, super.key});

  final LinuxWindowSystem system;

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
              child: BrowserWindowScope(
                windowId: window.id,
                // Each window has a navigator and overlays of its own, so a
                // menu or a dialog opens in the window it was asked for in.
                child: LinuxWindowFrame(
                  system: system,
                  window: window,
                  child: BirdApp(
                    themeMode: themeMode,
                    home: const DesktopWindowHome(),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
