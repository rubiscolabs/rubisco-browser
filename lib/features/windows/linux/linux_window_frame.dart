// See macos/mac_window_system.dart about the experimental API.
// ignore_for_file: implementation_imports, invalid_use_of_internal_member

import 'package:flutter/gestures.dart';
import 'package:flutter/src/widgets/_window_linux.dart';
import 'package:flutter/widgets.dart';
import 'package:rubisco_browser/features/windows/linux/linux_window_system.dart';

/// What goes around what a window shows: the edges it is resized by, which GTK
/// draws none of for a window without decorations, and being seen through while
/// it is parked.
class LinuxWindowFrame extends StatelessWidget {
  const LinuxWindowFrame({
    required this.system,
    required this.window,
    required this.child,
    super.key,
  });

  static const double _edge = 5;
  static const double _corner = 12;

  final LinuxWindowSystem system;
  final LinuxBrowserWindow window;
  final Widget child;

  Widget _handle(
    WindowDragEdge edge,
    MouseCursor cursor, {
    double? left,
    double? top,
    double? right,
    double? bottom,
    double? width,
    double? height,
  }) {
    return Positioned(
      left: left,
      top: top,
      right: right,
      bottom: bottom,
      width: width,
      height: height,
      child: MouseRegion(
        cursor: cursor,
        child: Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: (event) {
            if (event.buttons != kPrimaryMouseButton) return;
            system.startWindowResize(window.id, edge);
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // A popup keeps GTK's decorations, edges included, and holds no tab that
    // could leave it empty.
    if (window.kind == .popup) return child;

    return Directionality(
      textDirection: TextDirection.ltr,
      // Rebuilt with the window's size, which also changes as it goes into and
      // out of being maximized or full screen.
      child: LayoutBuilder(
        builder: (context, _) => ValueListenableBuilder<bool>(
          valueListenable: window.maximized,
          builder: (context, maximized, _) {
            final resizable =
                !maximized &&
                !window.controller.isDestroyed &&
                !system.isFullscreen(window.id);
            return Stack(
              fit: StackFit.expand,
              children: [
                // Left where it is while parked, so that it is as it was if the
                // window is seen again.
                ValueListenableBuilder<bool>(
                  valueListenable: window.parked,
                  child: child,
                  builder: (context, parked, child) =>
                      Opacity(opacity: parked ? 0 : 1, child: child),
                ),
                if (resizable) ...[
                  _handle(
                    .north,
                    SystemMouseCursors.resizeUp,
                    left: _corner,
                    right: _corner,
                    top: 0,
                    height: _edge,
                  ),
                  _handle(
                    .south,
                    SystemMouseCursors.resizeDown,
                    left: _corner,
                    right: _corner,
                    bottom: 0,
                    height: _edge,
                  ),
                  _handle(
                    .west,
                    SystemMouseCursors.resizeLeft,
                    top: _corner,
                    bottom: _corner,
                    left: 0,
                    width: _edge,
                  ),
                  _handle(
                    .east,
                    SystemMouseCursors.resizeRight,
                    top: _corner,
                    bottom: _corner,
                    right: 0,
                    width: _edge,
                  ),
                  _handle(
                    .northWest,
                    SystemMouseCursors.resizeUpLeft,
                    left: 0,
                    top: 0,
                    width: _corner,
                    height: _edge,
                  ),
                  // Shallow, to leave the close button under it clickable.
                  _handle(
                    .northEast,
                    SystemMouseCursors.resizeUpRight,
                    right: 0,
                    top: 0,
                    width: _corner,
                    height: _edge,
                  ),
                  _handle(
                    .southWest,
                    SystemMouseCursors.resizeDownLeft,
                    left: 0,
                    bottom: 0,
                    width: _corner,
                    height: _corner,
                  ),
                  _handle(
                    .southEast,
                    SystemMouseCursors.resizeDownRight,
                    right: 0,
                    bottom: 0,
                    width: _corner,
                    height: _corner,
                  ),
                ],
              ],
            );
          },
        ),
      ),
    );
  }
}
