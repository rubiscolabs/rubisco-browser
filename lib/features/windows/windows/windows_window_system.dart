// Flutter's windowing API is experimental and only exported from `src/`. See
// macos/mac_window_system.dart.
// ignore_for_file: implementation_imports, invalid_use_of_internal_member

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show AppExitType, ViewFocusEvent, ViewFocusState;

import 'package:bird_core/bird_core.dart';
import 'package:bird_window/bird_window.dart';
import 'package:flutter/services.dart';
import 'package:flutter/src/widgets/_window.dart';
import 'package:flutter/src/widgets/_window_win32.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:rubisco_browser/features/windows/window_system.dart';

/// One browser window: Flutter's window and the `HWND` under it.
class WindowsBrowserWindow {
  WindowsBrowserWindow._(this.id, this.kind, this.controller, this.native);

  final int id;
  final BrowserWindowKind kind;
  final WindowController controller;
  final WinWindow native;

  /// Changes when the window is maximized or restored.
  final ValueNotifier<bool> maximized = ValueNotifier(false);

  String? _title;
  bool _fullscreen = false;
}

/// A real window for each window of the session, all of them equals, as
/// `MacWindowSystem` has on macOS.
///
/// The app has no window of its own: the Windows runner starts the engine with
/// none (see `main.cpp`), and this makes and destroys them as the session
/// changes. The app quits when the session has none left, whichever went last.
///
/// Windows tells an app where its windows are and where the mouse is, so tab
/// drags work as they do on macOS. The title bar is taken away (the app draws
/// its own buttons: see [drawsWindowControls]) and the window keeps the border
/// that resizes it.
class WindowsWindowSystem extends WindowSystem
    with ChangeNotifier, WidgetsBindingObserver {
  /// Called when the user asks to close a window, with its close button.
  late void Function(int windowId) onCloseRequested;

  ProviderContainer? _container;
  final Map<int, WindowsBrowserWindow> _windows = {};
  final Map<int, ScreenRect> _prepared = {};
  final Map<int, List<void Function(bool)>> _fullscreenListeners = {};
  bool _syncing = false;
  bool _syncAgain = false;
  bool _quitting = false;

  /// The windows to render, in the order they were made.
  List<WindowsBrowserWindow> get windows => List.unmodifiable(_windows.values);

  /// Makes the session's windows, and follows it from then on.
  void start(ProviderContainer container) {
    _container = container;
    WidgetsBinding.instance.addObserver(this);
    container.listen<BrowserSession>(browserSessionProvider, (_, _) => _sync());
    _sync();
  }

  BrowserSession get _session => _container!.read(browserSessionProvider);

  // ------------------------------------------------------------ following the session

  void _sync() {
    // Making a window calls into the engine, which can come back with events
    // that change the session before the window is done being made.
    if (_syncing) {
      _syncAgain = true;
      return;
    }
    _syncing = true;
    var changed = false;
    try {
      do {
        _syncAgain = false;
        final session = _session;

        for (final id in _windows.keys.toList()) {
          if (session.window(id) != null) continue;
          _retire(_windows.remove(id)!);
          changed = true;
        }
        for (final model in session.windows) {
          if (_windows.containsKey(model.id)) continue;
          _windows[model.id] = _create(model);
          changed = true;
        }
      } while (_syncAgain);
    } finally {
      _syncing = false;
    }

    if (changed) {
      notifyListeners();
      WidgetsBinding.instance.scheduleFrame();
    }
    if (_session.isEmpty) _quit();
  }

  ScreenRect _defaultFrame(BrowserWindowModel model) {
    final focused = _session.focusOrder
        .map((id) => _windows[id])
        .nonNulls
        .firstOrNull;
    if (focused == null) {
      return WindowPlacement.centered(
        WinDesktop.visibleFrameAt(ScreenPoint.zero),
      );
    }
    final frame = focused.native.frame;
    return WindowPlacement.cascaded(
      frame,
      WinDesktop.visibleFrameAt(frame.center),
    );
  }

  WindowsBrowserWindow _create(BrowserWindowModel model) {
    final wanted = _prepared.remove(model.id) ?? _defaultFrame(model);
    final minimum = model.isPopup
        ? WindowPlacement.minimumPopupSize
        : WindowPlacement.minimumSize;
    final contentSize = Size(
      math.max(wanted.width, minimum.width),
      math.max(wanted.height, minimum.height),
    );

    final controller = WindowController(
      size: contentSize,
      constraints: BoxConstraints(
        minWidth: minimum.width,
        minHeight: minimum.height,
      ),
      title: 'Rubisco Browser',
      delegate: _WindowsWindowDelegate(this, model.id),
    );
    final native = WinWindow(
      (controller as WindowControllerWin32).windowHandle.address,
    );

    // The window is dressed and placed before Flutter has drawn into it.
    native.useHiddenTitleBar();
    native.frame = ScreenRect(
      wanted.left,
      wanted.top,
      contentSize.width,
      contentSize.height,
    );

    return WindowsBrowserWindow._(model.id, model.kind, controller, native);
  }

  /// Takes a window off screen at once, and destroys it once Flutter has
  /// stopped drawing into it.
  void _retire(WindowsBrowserWindow window) {
    _fullscreenListeners.remove(window.id);
    if (!window.controller.isDestroyed) window.native.setParked(true);
    window.native.dispose();

    WidgetsBinding.instance.addPostFrameCallback((_) {
      // Not from inside the frame, and not at once: a window that closes as a
      // drag ends still has the mouse going up to hear about.
      Timer(const Duration(milliseconds: 150), () {
        window.controller.destroy();
        window.controller.dispose();
        window.maximized.dispose();
      });
    });
  }

  void _quit() {
    if (_quitting) return;
    _quitting = true;
    unawaited(ServicesBinding.instance.exitApplication(AppExitType.required));
  }

  // The platform destroyed a window without being asked to.
  void _destroyedByPlatform(int windowId) {
    if (!_windows.containsKey(windowId) || _quitting) return;
    onCloseRequested(windowId);
  }

  // ------------------------------------------------------------ focus and size

  @override
  void didChangeViewFocus(ViewFocusEvent event) {
    if (event.state != ViewFocusState.focused) return;
    for (final window in _windows.values) {
      if (window.controller.isDestroyed) continue;
      if (window.controller.rootView.viewId != event.viewId) continue;
      final session = _session;
      _container!
          .read(browserSessionProvider.notifier)
          .commit(session.focusWindow(window.id));
      return;
    }
  }

  @override
  void didChangeMetrics() {
    // A window is maximized by the button, by the keyboard or by dragging it
    // to the top of the screen: this hears of all of them.
    for (final window in _windows.values) {
      if (window.controller.isDestroyed) continue;
      window.maximized.value = window.native.isMaximized;
    }
  }

  // ------------------------------------------------------------ WindowSystem

  /// The window, making it first if the session has it and this does not yet.
  WindowsBrowserWindow? _window(int windowId) {
    if (!_windows.containsKey(windowId) && _session.window(windowId) != null) {
      _sync();
    }
    final window = _windows[windowId];
    return window == null || window.controller.isDestroyed ? null : window;
  }

  @override
  bool get supportsMultipleWindows => true;

  @override
  bool get drawsWindowControls => true;

  @override
  bool isKeyWindow(int windowId) =>
      _window(windowId)?.controller.isActivated ?? false;

  @override
  void raise(int windowId) {
    final window = _window(windowId);
    if (window != null && window.native.isVisible) window.native.raise();
  }

  @override
  void setTitle(int windowId, String title) {
    final window = _window(windowId);
    if (window == null || window._title == title) return;
    window._title = title;
    window.controller.setTitle(title);
  }

  @override
  void startWindowDrag(int windowId) => _window(windowId)?.native.startDrag();

  @override
  void toggleMaximize(int windowId) {
    final window = _window(windowId);
    if (window == null) return;
    window.native.toggleMaximize();
    window.maximized.value = window.native.isMaximized;
  }

  @override
  void minimize(int windowId) => _window(windowId)?.native.minimize();

  @override
  bool isMaximized(int windowId) => _window(windowId)?.maximized.value ?? false;

  @override
  Listenable? windowStateOf(int windowId) => _window(windowId)?.maximized;

  @override
  bool isFullscreen(int windowId) => _window(windowId)?._fullscreen ?? false;

  @override
  Future<void> setFullscreen(int windowId, bool fullscreen) async {
    final window = _window(windowId);
    if (window == null) return;
    if (window._fullscreen == fullscreen) {
      // Nothing is going to change, so nothing is going to say it did.
      scheduleMicrotask(() => _reportFullscreen(windowId, fullscreen));
      return;
    }
    window.controller.setFullscreen(fullscreen);
    window._fullscreen = fullscreen;
    scheduleMicrotask(() => _reportFullscreen(windowId, fullscreen));
  }

  @override
  void Function() addFullscreenListener(
    int windowId,
    void Function(bool isFullscreen) listener,
  ) {
    final listeners = _fullscreenListeners.putIfAbsent(windowId, () => []);
    listeners.add(listener);
    return () => listeners.remove(listener);
  }

  void _reportFullscreen(int windowId, bool fullscreen) {
    for (final listener in _fullscreenListeners[windowId]?.toList() ?? []) {
      listener(fullscreen);
    }
  }

  @override
  ScreenRect? frameOf(int windowId) => _window(windowId)?.native.frame;

  @override
  ScreenPoint contentOriginOf(int windowId) =>
      _window(windowId)?.native.contentOrigin ?? ScreenPoint.zero;

  @override
  ScreenRect visibleScreenAt(ScreenPoint point) =>
      WinDesktop.visibleFrameAt(point);

  @override
  void prepareWindow(int windowId, ScreenRect frame) {
    _prepared[windowId] = frame;
  }

  @override
  void moveWindow(int windowId, ScreenPoint topLeft) =>
      _window(windowId)?.native.moveTo(topLeft);

  @override
  void setParked(int windowId, bool parked) =>
      _window(windowId)?.native.setParked(parked);

  @override
  int? windowAt(ScreenPoint point, Set<int> ignoring) {
    final owned = <int, int>{
      for (final window in _windows.values)
        if (!window.controller.isDestroyed) window.native.handle: window.id,
    };
    return WinDesktop.windowAt(point, owned, ignoring);
  }

  @override
  ScreenPoint cursorPosition() => WinDesktop.cursorPosition();

  @override
  bool primaryButtonDown() => WinDesktop.primaryButtonDown();
}

class _WindowsWindowDelegate with WindowControllerDelegate {
  _WindowsWindowDelegate(this._system, this._windowId);

  final WindowsWindowSystem _system;
  final int _windowId;

  // The default destroys the window on the spot. The session decides instead,
  // and the window goes when it leaves the session.
  @override
  void onWindowCloseRequested(WindowController controller) =>
      _system.onCloseRequested(_windowId);

  @override
  void onWindowDestroyed() => _system._destroyedByPlatform(_windowId);
}
