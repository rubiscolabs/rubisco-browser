// ignore_for_file: non_constant_identifier_names, camel_case_types
import 'dart:ffi';

import 'package:ffi/ffi.dart';

import '../geometry.dart';

// Win32, reached from Dart with dart:ffi like AppKit is on macOS: user32 is in
// every Windows, so there is nothing to compile.

final class _Rect extends Struct {
  @Int32()
  external int left;
  @Int32()
  external int top;
  @Int32()
  external int right;
  @Int32()
  external int bottom;
}

final class _Point extends Struct {
  @Int32()
  external int x;
  @Int32()
  external int y;
}

final class _MonitorInfo extends Struct {
  @Uint32()
  external int size;
  external _Rect monitor;
  external _Rect work;
  @Uint32()
  external int flags;
}

final DynamicLibrary _user32 = DynamicLibrary.open('user32.dll');
final DynamicLibrary _comctl32 = DynamicLibrary.open('comctl32.dll');

// Window subclassing, which is how this hears of a window's messages without
// the runner: a function that sees them first and hands on what it does not
// answer.
typedef _SubclassProc = IntPtr Function(
  IntPtr hwnd,
  Uint32 message,
  IntPtr wparam,
  IntPtr lparam,
  IntPtr id,
  IntPtr data,
);
final int Function(int, Pointer<NativeFunction<_SubclassProc>>, int, int)
_setWindowSubclass = _comctl32
    .lookupFunction<
      Int32 Function(
        IntPtr,
        Pointer<NativeFunction<_SubclassProc>>,
        IntPtr,
        IntPtr,
      ),
      int Function(int, Pointer<NativeFunction<_SubclassProc>>, int, int)
    >('SetWindowSubclass');
final int Function(int, Pointer<NativeFunction<_SubclassProc>>, int)
_removeWindowSubclass = _comctl32
    .lookupFunction<
      Int32 Function(IntPtr, Pointer<NativeFunction<_SubclassProc>>, IntPtr),
      int Function(int, Pointer<NativeFunction<_SubclassProc>>, int)
    >('RemoveWindowSubclass');
final int Function(int, int, int, int) _defSubclassProc = _comctl32
    .lookupFunction<
      IntPtr Function(IntPtr, Uint32, IntPtr, IntPtr),
      int Function(int, int, int, int)
    >('DefSubclassProc');

final int Function(int, Pointer<_Rect>) _getWindowRect = _user32
    .lookupFunction<
      Int32 Function(IntPtr, Pointer<_Rect>),
      int Function(int, Pointer<_Rect>)
    >('GetWindowRect');
final int Function(int, Pointer<_Point>) _clientToScreen = _user32
    .lookupFunction<
      Int32 Function(IntPtr, Pointer<_Point>),
      int Function(int, Pointer<_Point>)
    >('ClientToScreen');
final int Function(int, int, int, int, int, int, int) _setWindowPos = _user32
    .lookupFunction<
      Int32 Function(IntPtr, IntPtr, Int32, Int32, Int32, Int32, Uint32),
      int Function(int, int, int, int, int, int, int)
    >('SetWindowPos');
final int Function(int, int) _showWindow = _user32
    .lookupFunction<Int32 Function(IntPtr, Int32), int Function(int, int)>(
      'ShowWindow',
    );
final int Function(int) _isZoomed = _user32
    .lookupFunction<Int32 Function(IntPtr), int Function(int)>('IsZoomed');
final int Function(int) _isIconic = _user32
    .lookupFunction<Int32 Function(IntPtr), int Function(int)>('IsIconic');
final int Function(int) _isWindowVisible = _user32
    .lookupFunction<Int32 Function(IntPtr), int Function(int)>(
      'IsWindowVisible',
    );
final int Function(Pointer<_Point>) _getCursorPos = _user32
    .lookupFunction<Int32 Function(Pointer<_Point>), int Function(Pointer<_Point>)>(
      'GetCursorPos',
    );
final int Function(int) _getAsyncKeyState = _user32
    .lookupFunction<Int16 Function(Int32), int Function(int)>(
      'GetAsyncKeyState',
    );
final int Function(int) _getDpiForWindow = _user32
    .lookupFunction<Uint32 Function(IntPtr), int Function(int)>(
      'GetDpiForWindow',
    );
final int Function(int, int) _getSystemMetricsForDpi = _user32
    .lookupFunction<Int32 Function(Int32, Uint32), int Function(int, int)>(
      'GetSystemMetricsForDpi',
    );
final int Function() _getDpiForSystem = _user32
    .lookupFunction<Uint32 Function(), int Function()>('GetDpiForSystem');
// A POINT is two 32-bit integers, which x64 Windows passes in one register.
final int Function(int, int) _monitorFromPoint = _user32
    .lookupFunction<IntPtr Function(Int64, Uint32), int Function(int, int)>(
      'MonitorFromPoint',
    );
final int Function(int, Pointer<_MonitorInfo>) _getMonitorInfo = _user32
    .lookupFunction<
      Int32 Function(IntPtr, Pointer<_MonitorInfo>),
      int Function(int, Pointer<_MonitorInfo>)
    >('GetMonitorInfoW');
final int Function(int, int, int, int) _sendMessage = _user32
    .lookupFunction<
      IntPtr Function(IntPtr, Uint32, IntPtr, IntPtr),
      int Function(int, int, int, int)
    >('SendMessageW');
final int Function() _releaseCapture = _user32
    .lookupFunction<Int32 Function(), int Function()>('ReleaseCapture');
final int Function(int) _setForegroundWindow = _user32
    .lookupFunction<Int32 Function(IntPtr), int Function(int)>(
      'SetForegroundWindow',
    );
final int Function(int) _getTopWindow = _user32
    .lookupFunction<IntPtr Function(IntPtr), int Function(int)>('GetTopWindow');
final int Function(int, int) _getWindow = _user32
    .lookupFunction<IntPtr Function(IntPtr, Uint32), int Function(int, int)>(
      'GetWindow',
    );

const int _smCySizeFrame = 33;
const int _smCxPaddedBorder = 92;
const int _wmNcCalcSize = 0x0083;
const int _swHide = 0;
const int _swShowNoActivate = 4;
const int _swRestore = 9;
const int _swMinimize = 6;
const int _swMaximize = 3;
const int _swpNoSize = 0x0001;
const int _swpNoMove = 0x0002;
const int _swpNoZOrder = 0x0004;
const int _swpNoActivate = 0x0010;
const int _swpFrameChanged = 0x0020;
const int _wmNcLButtonDown = 0x00A1;
const int _htCaption = 2;
const int _gwHwndNext = 2;
const int _monitorDefaultToNearest = 2;
const int _vkLButton = 0x01;

/// Physical pixels to the logical points the rest of the app uses. Windows
/// scales each monitor on its own; one scale, the system's, is used for them
/// all, so that a point means the same thing on any of them.
double get _scale => _getDpiForSystem() / 96.0;

/// The mouse, and the screens, as Windows has them.
abstract final class WinDesktop {
  /// Where the mouse is, in logical points.
  static ScreenPoint cursorPosition() {
    final point = calloc<_Point>();
    try {
      _getCursorPos(point);
      return ScreenPoint(point.ref.x / _scale, point.ref.y / _scale);
    } finally {
      calloc.free(point);
    }
  }

  static bool primaryButtonDown() => _getAsyncKeyState(_vkLButton) & 0x8000 != 0;

  /// The part of the screen at [point] that the taskbar does not cover.
  static ScreenRect visibleFrameAt(ScreenPoint point) {
    final scale = _scale;
    final packed =
        ((point.y * scale).round() << 32) |
        ((point.x * scale).round() & 0xFFFFFFFF);
    final monitor = _monitorFromPoint(packed, _monitorDefaultToNearest);
    if (monitor == 0) return const ScreenRect(0, 0, 1440, 900);
    final info = calloc<_MonitorInfo>();
    try {
      info.ref.size = sizeOf<_MonitorInfo>();
      if (_getMonitorInfo(monitor, info) == 0) {
        return const ScreenRect(0, 0, 1440, 900);
      }
      final work = info.ref.work;
      return ScreenRect(
        work.left / scale,
        work.top / scale,
        (work.right - work.left) / scale,
        (work.bottom - work.top) / scale,
      );
    } finally {
      calloc.free(info);
    }
  }

  /// The id of the frontmost of [owned]'s windows at [point], leaving out
  /// [ignoring]; null if there is none, or another app's window is in front
  /// there.
  static int? windowAt(
    ScreenPoint point,
    Map<int, int> owned,
    Set<int> ignoring,
  ) {
    final scale = _scale;
    final x = (point.x * scale).round();
    final y = (point.y * scale).round();
    final rect = calloc<_Rect>();
    try {
      var hwnd = _getTopWindow(0);
      for (var i = 0; i < 4000 && hwnd != 0; i++) {
        if (_isWindowVisible(hwnd) != 0 && _isIconic(hwnd) == 0) {
          _getWindowRect(hwnd, rect);
          final r = rect.ref;
          if (x >= r.left && x < r.right && y >= r.top && y < r.bottom) {
            final id = owned[hwnd];
            if (id == null) return null;
            if (!ignoring.contains(id)) return id;
          }
        }
        hwnd = _getWindow(hwnd, _gwHwndNext);
      }
      return null;
    } finally {
      calloc.free(rect);
    }
  }
}

/// One window, by its `HWND`. Only good while the window lives.
final class WinWindow {
  WinWindow(this.handle) {
    if (handle == 0) throw ArgumentError('A WinWindow needs an HWND');
  }

  final int handle;

  NativeCallable<_SubclassProc>? _subclass;

  bool get isVisible => _isWindowVisible(handle) != 0;

  bool get isMaximized => _isZoomed(handle) != 0;

  /// Where the window is on screen, borders included, in logical points.
  ScreenRect get frame {
    final rect = calloc<_Rect>();
    try {
      _getWindowRect(handle, rect);
      final scale = _scale;
      final r = rect.ref;
      return ScreenRect(
        r.left / scale,
        r.top / scale,
        (r.right - r.left) / scale,
        (r.bottom - r.top) / scale,
      );
    } finally {
      calloc.free(rect);
    }
  }

  set frame(ScreenRect value) {
    final scale = _scale;
    _setWindowPos(
      handle,
      0,
      (value.left * scale).round(),
      (value.top * scale).round(),
      (value.width * scale).round(),
      (value.height * scale).round(),
      _swpNoZOrder | _swpNoActivate,
    );
  }

  /// Where the top left of what Flutter draws is, in logical points.
  ScreenPoint get contentOrigin {
    final point = calloc<_Point>();
    try {
      _clientToScreen(handle, point);
      final scale = _scale;
      return ScreenPoint(point.ref.x / scale, point.ref.y / scale);
    } finally {
      calloc.free(point);
    }
  }

  void moveTo(ScreenPoint topLeft) {
    final scale = _scale;
    _setWindowPos(
      handle,
      0,
      (topLeft.x * scale).round(),
      (topLeft.y * scale).round(),
      0,
      0,
      _swpNoSize | _swpNoZOrder | _swpNoActivate,
    );
  }

  /// Takes the title bar away without taking away what makes it a window of
  /// Windows': the animations of minimizing, maximizing and restoring, and
  /// snapping, are only had by a window that has a caption and the buttons'
  /// styles. So the window keeps its style, and what Flutter draws in is made
  /// to cover the caption instead (see [_onMessage]).
  void useHiddenTitleBar() {
    if (_subclass == null) {
      final callable = NativeCallable<_SubclassProc>.isolateLocal(
        _onMessage,
        exceptionalReturn: 0,
      );
      _subclass = callable;
      _setWindowSubclass(handle, callable.nativeFunction, 1, 0);
    }
    _setWindowPos(
      handle,
      0,
      0,
      0,
      0,
      0,
      _swpNoMove | _swpNoSize | _swpNoZOrder | _swpNoActivate | _swpFrameChanged,
    );
  }

  int _onMessage(int hwnd, int message, int wparam, int lparam, int id, int data) {
    if (message == _wmNcCalcSize && wparam != 0) {
      // The first of the rectangles is the window's, which the default answer
      // shrinks to what is inside the frame and below the caption.
      final rect = Pointer<_Rect>.fromAddress(lparam);
      final top = rect.ref.top;
      final result = _defSubclassProc(hwnd, message, wparam, lparam);
      if (_isZoomed(hwnd) == 0) {
        // Nothing is left of the frame at the top, nor of the caption.
        rect.ref.top = top;
      } else {
        // A maximized window is as much outside the screen as its frame is
        // thick, and what is drawn in has to be on the screen: only the
        // caption is given back.
        final dpi = _getDpiForWindow(hwnd);
        rect.ref.top =
            top +
            _getSystemMetricsForDpi(_smCySizeFrame, dpi) +
            _getSystemMetricsForDpi(_smCxPaddedBorder, dpi);
      }
      return result;
    }
    return _defSubclassProc(hwnd, message, wparam, lparam);
  }

  /// Stops listening to the window, before it is destroyed.
  void dispose() {
    final callable = _subclass;
    if (callable == null) return;
    _subclass = null;
    _removeWindowSubclass(handle, callable.nativeFunction, 1);
    callable.close();
  }

  /// Keeps the window alive out of sight, or brings it back.
  void setParked(bool parked) =>
      _showWindow(handle, parked ? _swHide : _swShowNoActivate);

  void raise() {
    if (_isIconic(handle) != 0) _showWindow(handle, _swRestore);
    _setForegroundWindow(handle);
  }

  void minimize() => _showWindow(handle, _swMinimize);

  void toggleMaximize() =>
      _showWindow(handle, isMaximized ? _swRestore : _swMaximize);

  /// Has the window follow the mouse, as dragging its title bar does. Only
  /// while the primary button is down.
  void startDrag() {
    _releaseCapture();
    _sendMessage(handle, _wmNcLButtonDown, _htCaption, 0);
  }
}
