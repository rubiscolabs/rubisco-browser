import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:ladybird/src/controller.dart';

/// Takes the system's mouse for the page that has locked the pointer, where the
/// platform can: macOS, and Android with a mouse. Elsewhere a page is told
/// straight away that it has lost the lock.
class LadybirdPointerLock {
  LadybirdPointerLock._() {
    if (_supported) _channel.setMethodCallHandler(_onCall);
  }

  static final LadybirdPointerLock instance = LadybirdPointerLock._();

  static bool get _supported =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.macOS);

  static const MethodChannel _channel = MethodChannel('ladybird/pointer_lock');

  LadybirdController? _owner;
  // What the platform's movement is multiplied by to be in device pixels.
  double _scale = 1;
  int _buttons = 0;

  /// Takes the mouse for [controller]'s page, which is drawn at
  /// [devicePixelRatio].
  Future<void> capture(
    LadybirdController controller,
    double devicePixelRatio,
  ) async {
    if (identical(_owner, controller)) return;
    var captured = false;
    if (_supported) {
      _owner = controller;
      // macOS counts in points, Android in pixels.
      _scale = defaultTargetPlatform == TargetPlatform.macOS
          ? devicePixelRatio
          : 1;
      _buttons = 0;
      try {
        captured = await _channel.invokeMethod<bool>('lock') ?? false;
      } on PlatformException catch (error) {
        debugPrint('The mouse could not be captured: $error');
      } on MissingPluginException catch (error) {
        debugPrint('The mouse cannot be captured: $error');
      }
    }
    if (!captured) {
      if (identical(_owner, controller)) _owner = null;
      controller.exitPointerLock();
    }
  }

  /// Gives the mouse back, if [controller]'s page has it.
  void release(LadybirdController controller) {
    if (!identical(_owner, controller)) return;
    _owner = null;
    _channel.invokeMethod<void>('unlock').catchError((Object error) {
      debugPrint('The mouse could not be given back: $error');
    });
  }

  Future<void> _onCall(MethodCall call) async {
    final owner = _owner;
    if (owner == null) return;
    switch (call.method) {
      case 'motion':
        final delta = call.arguments as List;
        owner.dispatchPointerLockMotion(
          (delta[0] as num) * _scale,
          (delta[1] as num) * _scale,
          buttons: _buttons,
        );
      // Only Android reports these: elsewhere clicks arrive as they ever do.
      case 'button':
        final [button as int, pressed as bool] = call.arguments as List;
        _buttons = pressed ? _buttons | button : _buttons & ~button;
        owner.dispatchMouseEvent(
          type: pressed
              ? LadybirdController.mouseDown
              : LadybirdController.mouseUp,
          x: 0,
          y: 0,
          button: button,
          buttons: _buttons,
          modifiers: 0,
          wheelDeltaX: 0,
          wheelDeltaY: 0,
        );
      case 'released':
        _owner = null;
        owner.exitPointerLock();
    }
  }
}
