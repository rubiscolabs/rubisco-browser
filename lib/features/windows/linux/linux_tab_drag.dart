import 'dart:ffi';

import 'package:ffi/ffi.dart';

/// How a tab drag stands, in the order of `RubiscoTabDragPhase`.
enum LinuxTabDragPhase {
  idle,
  dragging,

  /// The mouse button was let go.
  released,

  /// Escape, or the drag could not start or go on.
  cancelled,
}

final class _State extends Struct {
  @Int32()
  external int phase;

  @Int32()
  external int begun;

  external Pointer<Void> window;

  @Double()
  external double x;

  @Double()
  external double y;
}

/// What the drag says at one moment.
typedef LinuxTabDragState = ({
  LinuxTabDragPhase phase,

  /// Whether the compositor has begun the drag. Until it has, the rest says
  /// nothing of where the mouse is.
  bool begun,

  /// The address of the app's `GtkWindow` under the mouse, leaving out the one
  /// being carried, or 0 over none of them.
  int window,

  /// Where in what Flutter draws in that window.
  double x,
  double y,
});

/// The Dart end of `linux/runner/tab_drag.cc`, whose functions are in the
/// app's own executable. A window is the address of its `GtkWindow`.
///
/// Everything is answered at once, which the tab drag needs: it asks where the
/// mouse is many times a second, and has to have a window following it before
/// that window is first shown.
class LinuxTabDrag {
  late final bool Function() _initialize = DynamicLibrary.process()
      .lookupFunction<Bool Function(), bool Function()>(
        'rubisco_tab_drag_initialize',
      );

  late final bool Function(Pointer<Void>) _start = DynamicLibrary.process()
      .lookupFunction<
        Bool Function(Pointer<Void>),
        bool Function(Pointer<Void>)
      >('rubisco_tab_drag_start');

  late final void Function(Pointer<Void>, int, int) _attach =
      DynamicLibrary.process()
          .lookupFunction<
            Void Function(Pointer<Void>, Int32, Int32),
            void Function(Pointer<Void>, int, int)
          >('rubisco_tab_drag_attach');

  late final void Function(Pointer<_State>) _read = DynamicLibrary.process()
      .lookupFunction<
        Void Function(Pointer<_State>),
        void Function(Pointer<_State>)
      >('rubisco_tab_drag_state');

  late final bool Function(Pointer<Void>) _hide = DynamicLibrary.process()
      .lookupFunction<
        Bool Function(Pointer<Void>),
        bool Function(Pointer<Void>)
      >('rubisco_tab_drag_hide');

  late final void Function(Pointer<Void>) _show = DynamicLibrary.process()
      .lookupFunction<
        Void Function(Pointer<Void>),
        void Function(Pointer<Void>)
      >('rubisco_tab_drag_show');

  late final void Function(Pointer<Void>) _seeThrough = DynamicLibrary.process()
      .lookupFunction<
        Void Function(Pointer<Void>),
        void Function(Pointer<Void>)
      >('rubisco_tab_drag_see_through');

  /// Kept for the life of the app, as this is.
  late final Pointer<_State> _state = calloc<_State>();

  /// Gets ready, and says whether tabs can be dragged between windows here. Has
  /// to be called before the button goes down that a drag starts from.
  bool initialize() => _initialize();

  /// Starts a drag with the left button held down in [window].
  bool start(int window) => _start(Pointer.fromAddress(window));

  /// Has [window] follow the mouse for the rest of the drag, holding it at
  /// [xOffset], [yOffset] from its top left corner.
  void attach(int window, int xOffset, int yOffset) =>
      _attach(Pointer.fromAddress(window), xOffset, yOffset);

  /// Hides [window], which also stops it following the mouse. Answers false,
  /// leaving it be, for the window the drag that is on started from.
  bool hide(int window) => _hide(Pointer.fromAddress(window));

  void show(int window) => _show(Pointer.fromAddress(window));

  /// Lets what is behind [window] show through where it draws nothing.
  void seeThrough(int window) => _seeThrough(Pointer.fromAddress(window));

  LinuxTabDragState get state {
    _read(_state);
    final state = _state.ref;
    return (
      phase: LinuxTabDragPhase.values[state.phase],
      begun: state.begun != 0,
      window: state.window.address,
      x: state.x,
      y: state.y,
    );
  }
}
