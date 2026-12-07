import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// One step of the momentum macOS makes of a trackpad scroll after the fingers
/// lift. [dx] and [dy] are in logical pixels, signed as a scroll's own deltas
/// are (positive [dy] when the content follows fingers moving down).
class NativeMomentumEvent {
  const NativeMomentumEvent(this.dx, this.dy, this.phase, this.time);

  final double dx;
  final double dy;

  /// Where it stands: [began], [changed], [ended] or [cancelled].
  final int phase;

  /// When the system made it, in seconds.
  final double time;

  static const began = 1;
  static const changed = 2;
  static const ended = 3;
  static const cancelled = 4;
}

/// The momentum macOS itself makes of a trackpad scroll. Flutter's macOS
/// embedder drops it and has the framework make one, on the curve of another
/// platform; the macOS plugin passes it on instead, so that a page glides as it
/// does in any other Mac app, and as Ladybird's own frontend has it do.
class NativeMomentum {
  NativeMomentum._();

  static final NativeMomentum instance = NativeMomentum._();

  /// Whether there is any to be had: on macOS, where the plugin sends it.
  static bool get isAvailable =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS;

  static const MethodChannel _channel = MethodChannel('ladybird/momentum');
  final StreamController<NativeMomentumEvent> _events =
      StreamController<NativeMomentumEvent>.broadcast();
  bool _listening = false;

  Stream<NativeMomentumEvent> get events {
    if (!_listening && isAvailable) {
      _listening = true;
      _channel.setMethodCallHandler((call) async {
        if (call.method != 'momentum') return;
        final arguments = call.arguments as Map<Object?, Object?>;
        _events.add(
          NativeMomentumEvent(
            (arguments['dx'] as num).toDouble(),
            (arguments['dy'] as num).toDouble(),
            arguments['phase'] as int,
            (arguments['time'] as num).toDouble(),
          ),
        );
      });
    }
    return _events.stream;
  }
}
