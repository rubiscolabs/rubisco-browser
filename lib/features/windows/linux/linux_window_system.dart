// Flutter's windowing API is experimental and only exported from `src/`. See
// macos/mac_window_system.dart.
// ignore_for_file: implementation_imports, invalid_use_of_internal_member

import 'dart:async';
import 'dart:ffi' as ffi;
import 'dart:math' as math;
import 'dart:ui'
    show AppExitType, ViewFocusDirection, ViewFocusEvent, ViewFocusState;

import 'package:bird_core/bird_core.dart';
import 'package:flutter/gestures.dart' show kPrimaryButton;
import 'package:flutter/services.dart';
import 'package:flutter/src/widgets/_window.dart';
import 'package:flutter/src/widgets/_window_linux.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:rubisco_browser/features/windows/linux/linux_tab_drag.dart';
import 'package:rubisco_browser/features/windows/window_system.dart';

/// Keeps a Wayland compositor from giving a window a title bar of its own; in
/// the app's own executable, see `linux/runner/my_application.cc`.
final void Function(ffi.Pointer<ffi.Void>) _drawOwnTitleBar =
    ffi.DynamicLibrary.process().lookupFunction<
      ffi.Void Function(ffi.Pointer<ffi.Void>),
      void Function(ffi.Pointer<ffi.Void>)
    >('rubisco_draw_own_title_bar');

/// One browser window: Flutter's window and the `GtkWindow` under it.
class LinuxBrowserWindow {
  LinuxBrowserWindow._(this.id, this.kind, this.controller, this.handle);

  final int id;
  final BrowserWindowKind kind;
  final WindowController controller;

  /// The `GtkWindow`'s address.
  final int handle;

  /// Changes when the window is maximized or restored.
  final ValueNotifier<bool> maximized = ValueNotifier(false);

  /// Whether the window is to be seen through, kept alive but out of sight.
  final ValueNotifier<bool> parked = ValueNotifier(false);

  /// Whether it is parked by being hidden instead.
  bool _hidden = false;

  late final VoidCallback _listener;
  bool _active = false;
  bool _fullscreen = false;

  /// Whether it has had the keyboard, and so has been on screen.
  bool _shown = false;
  String? _title;
}

/// A real window for each window of the session, all of them equals, as
/// `MacWindowSystem` has on macOS.
///
/// The window the GTK runner makes is never drawn into, so it never shows.
///
/// Tabs are dragged by [TabDrag], as on macOS. What it is told is made
/// differently, because on Wayland an app cannot know where its windows are,
/// place them, or ask where the mouse is:
///
/// - Each window is given coordinates of its own, too far from any other's to
///   overlap. So a point still says which window it is in and where.
/// - While a tab is dragged, a Wayland drag says which window the mouse is over
///   and where in it (see [LinuxTabDrag]).
/// - A window is never put anywhere. One that is to follow the mouse is handed
///   to the compositor, which moves it.
///
/// Where tabs cannot be carried between windows (X11, or a compositor without
/// the xdg-toplevel-drag protocol), a tab only slides along its strip.
class LinuxWindowSystem extends WindowSystem with ChangeNotifier {
  /// Called when the user asks to close a window.
  late void Function(int windowId) onCloseRequested;

  /// How far apart the windows' coordinates start, which is further than any
  /// window is wide.
  static const double _windowSpacing = 100000;

  /// Where the mouse is said to be over none of the app's windows.
  static const ScreenPoint _nowhere = ScreenPoint(-50000, -50000);

  final LinuxTabDrag _tabDrag = LinuxTabDrag();

  /// Whether a Wayland drag has the mouse, for a tab being dragged.
  bool _draggingTab = false;

  /// Where the mouse was last seen in that drag, and over which window.
  ScreenPoint _cursor = _nowhere;
  int? _hovered;

  ProviderContainer? _container;
  final Map<int, LinuxBrowserWindow> _windows = {};
  final Map<int, ScreenRect> _prepared = {};
  final Map<int, List<void Function(bool)>> _fullscreenListeners = {};
  bool _syncing = false;
  bool _syncAgain = false;
  bool _quitting = false;

  /// The windows to render, in the order they were made.
  List<LinuxBrowserWindow> get windows => List.unmodifiable(_windows.values);

  /// Makes the session's windows, and follows it from then on.
  void start(ProviderContainer container) {
    _container = container;
    // Before there is a window to press the mouse button in.
    _tabDrag.initialize();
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

  LinuxBrowserWindow _create(BrowserWindowModel model) {
    final wanted =
        _prepared.remove(model.id)?.size ?? WindowPlacement.defaultSize;
    final isPopup = model.isPopup;

    // A popup keeps GTK's title bar, which is outside what Flutter draws in.
    final titleBar = isPopup ? 28.0 : 0.0;
    final minimum = isPopup
        ? WindowPlacement.minimumPopupSize
        : WindowPlacement.minimumSize;
    final controller = WindowController(
      size: Size(
        math.max(wanted.width, minimum.width),
        math.max(wanted.height - titleBar, minimum.height),
      ),
      constraints: BoxConstraints(
        minWidth: minimum.width,
        minHeight: minimum.height,
      ),
      title: 'Rubisco Browser',
      delegate: _LinuxWindowDelegate(this, model.id),
    );
    final linux = controller as WindowControllerLinux;
    // The window shows itself once Flutter has drawn into it, so it is dressed
    // before anyone sees it.
    if (!isPopup) {
      linux.setDecorated(false);
      _drawOwnTitleBar(ffi.Pointer.fromAddress(linux.windowHandle.address));
    }

    final window = LinuxBrowserWindow._(
      model.id,
      model.kind,
      controller,
      linux.windowHandle.address,
    );
    window._listener = () => _onWindowChanged(window);
    controller.addListener(window._listener);
    return window;
  }

  /// Takes a window out of the app, and destroys it once Flutter has stopped
  /// drawing into it.
  void _retire(LinuxBrowserWindow window) {
    _fullscreenListeners.remove(window.id);
    window.controller.removeListener(window._listener);

    WidgetsBinding.instance.addPostFrameCallback((_) {
      // Not from inside the frame, and not at once: a window that closes as a
      // drag ends still has the mouse going up to hear about.
      Timer(const Duration(milliseconds: 150), () {
        window.controller.destroy();
        window.controller.dispose();
        window.maximized.dispose();
        window.parked.dispose();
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

  // GTK says something about the window changed: its size, its state or which
  // one has the keyboard.
  void _onWindowChanged(LinuxBrowserWindow window) {
    final controller = window.controller;
    if (controller.isDestroyed || !identical(_windows[window.id], window)) {
      return;
    }

    final active = controller.isActivated;
    if (active != window._active) {
      window._active = active;
      if (active) {
        window._shown = true;
        _onFocused(window);
      }
    }

    window.maximized.value = controller.isMaximized;

    final fullscreen = controller.isFullscreen;
    if (fullscreen != window._fullscreen) {
      window._fullscreen = fullscreen;
      _reportFullscreen(window.id, fullscreen);
    }
  }

  void _onFocused(LinuxBrowserWindow window) {
    _container!
        .read(browserSessionProvider.notifier)
        .commit(_session.focusWindow(window.id));
    // Flutter's Linux embedder does not say which view has the keyboard, and
    // without that, typing in one window can go to a field in another.
    WidgetsBinding.instance.platformDispatcher.onViewFocusChange?.call(
      ViewFocusEvent(
        viewId: window.controller.rootView.viewId,
        state: ViewFocusState.focused,
        direction: ViewFocusDirection.undefined,
      ),
    );
  }

  // ------------------------------------------------------------ WindowSystem

  /// The window, making it first if the session has it and this does not yet.
  LinuxBrowserWindow? _window(int windowId) {
    if (!_windows.containsKey(windowId) &&
        _container != null &&
        _session.window(windowId) != null) {
      _sync();
    }
    final window = _windows[windowId];
    return window == null || window.controller.isDestroyed ? null : window;
  }

  int? _idOfHandle(int handle) {
    for (final window in _windows.values) {
      if (window.handle == handle) return window.id;
    }
    return null;
  }

  @override
  bool get supportsMultipleWindows => true;

  @override
  bool isKeyWindow(int windowId) =>
      _window(windowId)?.controller.isActivated ?? false;

  @override
  void raise(int windowId) {
    final window = _window(windowId);
    // A new window brings itself forward when it first draws. Doing it sooner
    // would show it empty.
    if (window != null && window._shown) window.controller.activate();
  }

  @override
  void setTitle(int windowId, String title) {
    final window = _window(windowId);
    if (window == null || window._title == title) return;
    window._title = title;
    window.controller.setTitle(title);
  }

  @override
  void startWindowDrag(int windowId) {
    final controller = _window(windowId)?.controller as WindowControllerLinux?;
    controller?.beginMoveDrag(button: kPrimaryButton);
  }

  /// Resizes the window from [edge] with the mouse button that is down on it.
  void startWindowResize(int windowId, WindowDragEdge edge) {
    final controller = _window(windowId)?.controller as WindowControllerLinux?;
    controller?.beginResizeDrag(edge: edge, button: kPrimaryButton);
  }

  @override
  bool get drawsWindowControls => true;

  @override
  void minimize(int windowId) =>
      _window(windowId)?.controller.setMinimized(true);

  @override
  bool isMaximized(int windowId) =>
      _window(windowId)?.controller.isMaximized ?? false;

  @override
  Listenable? windowStateOf(int windowId) => _window(windowId)?.maximized;

  @override
  void toggleMaximize(int windowId) {
    final controller = _window(windowId)?.controller;
    controller?.setMaximized(!controller.isMaximized);
  }

  @override
  bool isFullscreen(int windowId) =>
      _window(windowId)?.controller.isFullscreen ?? false;

  @override
  Future<void> setFullscreen(int windowId, bool fullscreen) async {
    final window = _window(windowId);
    if (window == null) return;
    if (window.controller.isFullscreen == fullscreen) {
      // Nothing is going to change, so nothing is going to say it did.
      scheduleMicrotask(() => _reportFullscreen(windowId, fullscreen));
      return;
    }
    window.controller.setFullscreen(fullscreen);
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

  // ------------------------------------------------------------ where windows are

  @override
  bool get knowsWindowPositions => false;

  /// Only the size is the window's own: the position is the made-up one.
  @override
  ScreenRect? frameOf(int windowId) {
    final controller = _window(windowId)?.controller;
    if (controller == null) return null;
    final origin = contentOriginOf(windowId);
    // A window that fills the screen says nothing of the size to give another.
    if (controller.isMaximized || controller.isFullscreen) {
      return ScreenRect.from(origin, WindowPlacement.defaultSize);
    }
    final size = controller.contentSize;
    return ScreenRect(origin.x, origin.y, size.width, size.height);
  }

  @override
  ScreenPoint contentOriginOf(int windowId) =>
      ScreenPoint(windowId * _windowSpacing, 0);

  @override
  void prepareWindow(int windowId, ScreenRect frame) {
    _prepared[windowId] = frame;
  }

  /// A window is only ever moved to keep it under the mouse as a tab is
  /// dragged, which the compositor does once it is told to. [topLeft] says
  /// where in the window the mouse is to hold it.
  @override
  void moveWindow(int windowId, ScreenPoint topLeft) {
    final window = _window(windowId);
    if (!_draggingTab || window == null) return;
    final hold = _cursor - topLeft;
    _tabDrag.attach(window.handle, hold.x.round(), hold.y.round());
  }

  /// A parked window is hidden, which takes it off the screen at once. The one
  /// a tab drag started from cannot be, as that would end the drag: it stays
  /// where it is and is made see-through. The mouse needs no keeping off it, as
  /// the compositor looks past a window it is carrying.
  @override
  void setParked(int windowId, bool parked) {
    final window = _window(windowId);
    if (window == null) return;
    if (parked == (window._hidden || window.parked.value)) return;

    if (window._hidden) {
      window._hidden = false;
      _tabDrag.show(window.handle);
      return;
    }
    if (parked && _tabDrag.hide(window.handle)) {
      window._hidden = true;
      return;
    }

    final linux = window.controller as WindowControllerLinux;
    linux.setAppPaintable(parked);
    linux.setBackgroundColor(
      parked ? const Color(0x00000000) : const Color(0xFF000000),
    );
    window.parked.value = parked;
    if (parked) _tabDrag.seeThrough(window.handle);
  }

  @override
  int? windowAt(ScreenPoint point, Set<int> ignoring) {
    // Only ever asked about where the mouse is.
    final hovered = _hovered;
    return hovered == null || ignoring.contains(hovered) ? null : hovered;
  }

  // ------------------------------------------------------------ the mouse in a tab drag

  @override
  bool beginTabDrag(int windowId, ScreenPoint pointer) {
    final window = _window(windowId);
    if (window == null || !_tabDrag.start(window.handle)) return false;
    _draggingTab = true;
    _hovered = windowId;
    _cursor = contentOriginOf(windowId) + pointer;
    return true;
  }

  @override
  void endTabDrag() {
    _draggingTab = false;
    _hovered = null;
    _cursor = _nowhere;
  }

  @override
  ScreenPoint? cursorPosition() {
    if (!_draggingTab) return null;
    final state = _tabDrag.state;
    // Before the drag begins, the mouse is where it was pressed. After it ends,
    // it is where it was let go.
    if (state.phase == LinuxTabDragPhase.dragging && state.begun) {
      final id = _idOfHandle(state.window);
      _hovered = id;
      _cursor = id == null
          ? _nowhere
          : contentOriginOf(id) + ScreenPoint(state.x, state.y);
    }
    return _cursor;
  }

  @override
  bool primaryButtonDown() =>
      _draggingTab && _tabDrag.state.phase == LinuxTabDragPhase.dragging;

  @override
  bool get tabDragCancelled =>
      _tabDrag.state.phase == LinuxTabDragPhase.cancelled;

  /// Only a drag the compositor is in on can take a window with it.
  @override
  bool get canCarryWindows => _draggingTab;
}

class _LinuxWindowDelegate with WindowControllerDelegate {
  _LinuxWindowDelegate(this._system, this._windowId);

  final LinuxWindowSystem _system;
  final int _windowId;

  // The default destroys the window on the spot. The session decides instead,
  // and the window goes when it leaves the session.
  @override
  void onWindowCloseRequested(WindowController controller) =>
      _system.onCloseRequested(_windowId);

  @override
  void onWindowDestroyed() => _system._destroyedByPlatform(_windowId);
}
