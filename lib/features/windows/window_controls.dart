import 'package:bird_ui/bird_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:rubisco_browser/features/windows/browser_shell.dart';
import 'package:rubisco_browser/features/windows/window_scope.dart';
import 'package:rubisco_browser/features/windows/window_system.dart';

/// The buttons at the right end of a window's top bar that minimize, maximize
/// and close it. Nothing where the platform draws its own.
class WindowControls extends ConsumerWidget {
  const WindowControls({super.key});

  static const double _buttonSize = 30;
  static const double _iconSize = 14;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final windows = ref.read(windowSystemProvider);
    if (!windows.drawsWindowControls) return const SizedBox.shrink();
    final windowId = BrowserWindowScope.of(context);

    return ListenableBuilder(
      listenable:
          windows.windowStateOf(windowId) ?? const AlwaysStoppedAnimation(0),
      builder: (context, _) {
        final maximized = windows.isMaximized(windowId);
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 4,
            children: [
              BirdToolbarButton(
                glyph: BirdGlyph.minus,
                tooltip: 'Minimize',
                size: _buttonSize,
                iconSize: _iconSize,
                onPressed: () => windows.minimize(windowId),
              ),
              BirdToolbarButton(
                glyph: maximized
                    ? BirdGlyph.windowRestore
                    : BirdGlyph.windowMaximize,
                tooltip: maximized ? 'Restore' : 'Maximize',
                size: _buttonSize,
                iconSize: _iconSize,
                onPressed: () => windows.toggleMaximize(windowId),
              ),
              BirdToolbarButton(
                glyph: BirdGlyph.close,
                tooltip: 'Close',
                size: _buttonSize,
                iconSize: _iconSize,
                onPressed: () =>
                    ref.read(browserShellProvider).closeWindow(windowId),
              ),
            ],
          ),
        );
      },
    );
  }
}
