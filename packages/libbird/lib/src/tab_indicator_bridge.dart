import 'dart:ffi' as ffi;
import 'dart:io';

import 'package:flutter/foundation.dart';

typedef _IndicatorNative = ffi.Void Function(ffi.Int, ffi.Int, ffi.Bool);

/// What a tab does that its strip may show. Mirrors `LadybirdTabIndicator` in
/// the engine's C interface.
enum LadybirdTabIndicator {
  playingAudio,
  usingLocation,
  usingMicrophone,
  usingCamera,
}

/// What the engine says tabs are doing, and the tab's own mute switch.
class LadybirdTabIndicators {
  LadybirdTabIndicators._();

  static final LadybirdTabIndicators instance = LadybirdTabIndicators._();

  late final ffi.DynamicLibrary _library = Platform.isAndroid
      ? ffi.DynamicLibrary.open('libengine.so')
      : ffi.DynamicLibrary.process();

  late final _setCallback = _library
      .lookupFunction<
        ffi.Void Function(
          ffi.Int,
          ffi.Pointer<ffi.NativeFunction<_IndicatorNative>>,
        ),
        void Function(int, ffi.Pointer<ffi.NativeFunction<_IndicatorNative>>)
      >('set_tab_indicator_callback');
  late final _toggleMuted = _library
      .lookupFunction<ffi.Bool Function(ffi.Int), bool Function(int)>(
        'toggle_tab_muted',
      );

  ffi.NativeCallable<_IndicatorNative>? _callable;
  bool _unavailable = false;

  final Map<int, ValueNotifier<bool>> _playingAudio = {};
  final Map<int, ValueNotifier<bool>> _muted = {};

  /// Whether the tab of view [viewId] is playing audio, for as long as the
  /// engine says it is: a moment after it stops.
  ValueListenable<bool> playingAudio(int viewId) {
    _follow(viewId);
    return _playingAudio.putIfAbsent(viewId, () => ValueNotifier(false));
  }

  /// Whether the tab of view [viewId] is muted.
  ValueListenable<bool> muted(int viewId) =>
      _muted.putIfAbsent(viewId, () => ValueNotifier(false));

  /// Mutes the tab, or lets it be heard again.
  void toggleMuted(int viewId) {
    if (_unavailable) return;
    try {
      _muted.putIfAbsent(viewId, () => ValueNotifier(false)).value =
          _toggleMuted(viewId);
    } on ArgumentError catch (error) {
      _unavailable = true;
      debugPrint('Tabs cannot be muted by this engine: $error');
    }
  }

  /// Lets go of what is kept for a tab that is gone.
  void forget(int viewId) {
    _playingAudio.remove(viewId);
    _muted.remove(viewId);
  }

  void _follow(int viewId) {
    if (_unavailable || _playingAudio.containsKey(viewId)) return;
    _callable ??= ffi.NativeCallable<_IndicatorNative>.listener(_onIndicator);
    try {
      _setCallback(viewId, _callable!.nativeFunction);
    } on ArgumentError catch (error) {
      _unavailable = true;
      debugPrint('Tabs do not report what they do in this engine: $error');
    }
  }

  void _onIndicator(int viewId, int indicator, bool visible) {
    if (indicator != LadybirdTabIndicator.playingAudio.index) return;
    final notifier = _playingAudio[viewId];
    if (notifier != null) notifier.value = visible;
  }
}
