import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'theme.dart';

/// Desktop scrolling: thin bars, and no glow or bounce.
class BirdScrollBehavior extends ScrollBehavior {
  const BirdScrollBehavior();

  @override
  ScrollPhysics getScrollPhysics(BuildContext context) =>
      defaultTargetPlatform == TargetPlatform.macOS
      ? const MacScrollPhysics()
      : const ClampingScrollPhysics();

  @override
  Widget buildOverscrollIndicator(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) => child;

  @override
  Widget buildScrollbar(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) {
    if (axisDirectionToAxis(details.direction) == Axis.horizontal) return child;
    return RawScrollbar(
      controller: details.controller,
      thickness: 7,
      radius: const Radius.circular(4),
      padding: const EdgeInsets.all(1),
      thumbColor: context.bird.textSecondary.withValues(alpha: 0.45),
      fadeDuration: const Duration(milliseconds: 200),
      timeToFade: const Duration(milliseconds: 800),
      child: child,
    );
  }
}

/// How far and how long a flick glides, as macOS does it rather than as iOS or
/// Android do. Flutter's macOS embedder drops the system's own momentum events
/// and leaves the glide to the framework, whose curves are those of other
/// platforms: iOS's decays more slowly than the system's, and Android's is
/// something else again.
///
/// The curve is WebKit's account of the system one (MomentumEventDispatcher):
/// every 8 ms the speed keeps 0.975 of itself, and a slow glide, under 250 px/s,
/// is pulled toward 0.91 so that it settles instead of crawling. It ends when a
/// 60 Hz step would move less than half a pixel. The system's acceleration
/// curve and a user's scrolling speed are not part of it.
///
/// Edges clamp, as the rest of the app does, with no bounce.
class MacScrollPhysics extends ClampingScrollPhysics {
  const MacScrollPhysics({super.parent});

  @override
  MacScrollPhysics applyTo(ScrollPhysics? ancestor) =>
      MacScrollPhysics(parent: buildParent(ancestor));

  @override
  Simulation? createBallisticSimulation(
    ScrollMetrics position,
    double velocity,
  ) {
    // Past an edge, the clamping physics bring it back.
    if (position.outOfRange) {
      return super.createBallisticSimulation(position, velocity);
    }
    if (velocity.abs() < minFlingVelocity) return null;
    final glide = MacMomentumSimulation(
      position: position.pixels,
      velocity: velocity.clamp(-maxFlingVelocity, maxFlingVelocity),
    );
    return _ClampedGlide(
      glide,
      position.minScrollExtent,
      position.maxScrollExtent,
    );
  }
}

/// A glide at [velocity] (logical pixels per second) from [position], on the
/// curve [MacScrollPhysics] describes.
class MacMomentumSimulation extends Simulation {
  MacMomentumSimulation({
    required double position,
    required double velocity,
    super.tolerance,
  }) {
    _positions.add(position);
    var v = velocity;
    var x = position;
    // Walk the glide in small steps, each exact for the speed it starts at.
    while (v.abs() > endSpeed && _positions.length < _maximumSteps) {
      final next = v * math.exp(-decayPerSecond(v.abs()) * _step);
      x += (v + next) / 2 * _step;
      v = next;
      _positions.add(x);
    }
    _duration = (_positions.length - 1) * _step;
  }

  /// A glide ends when a 60 Hz step would move less than half a pixel.
  static const double endSpeed = 30;

  static const double _step = 1 / 240;
  static const int _maximumSteps = 240 * 20;
  static const double _strongKeep = 0.975;
  static const double _weakKeep = 0.91;
  static const double _weakSpeed = 250;
  static const double _keepInterval = 0.008;

  /// How fast a glide at [speed] slows, as the exponent of e per second.
  static double decayPerSecond(double speed) {
    final weak = math.max(0.0, (_weakSpeed - speed) / _weakSpeed);
    final keep = _strongKeep - (_strongKeep - _weakKeep) * weak;
    return -math.log(keep) / _keepInterval;
  }

  final List<double> _positions = [];
  late final double _duration;

  /// How long the glide takes, in seconds.
  double get duration => _duration;

  @override
  double x(double time) {
    if (time <= 0) return _positions.first;
    if (time >= _duration) return _positions.last;
    final at = time / _step;
    final index = at.floor();
    final fraction = at - index;
    return _positions[index] +
        (_positions[index + 1] - _positions[index]) * fraction;
  }

  @override
  double dx(double time) {
    if (time < 0 || time >= _duration) return 0;
    final index = (time / _step).floor();
    return (_positions[index + 1] - _positions[index]) / _step;
  }

  @override
  bool isDone(double time) => time >= _duration;
}

/// A glide that stops at the edges instead of passing them.
class _ClampedGlide extends Simulation {
  _ClampedGlide(this._glide, this._min, this._max)
    : super(tolerance: _glide.tolerance);

  final MacMomentumSimulation _glide;
  final double _min;
  final double _max;

  @override
  double x(double time) => _glide.x(time).clamp(_min, _max);

  @override
  double dx(double time) {
    final raw = _glide.x(time);
    return raw < _min || raw > _max ? 0 : _glide.dx(time);
  }

  @override
  bool isDone(double time) {
    final raw = _glide.x(time);
    return _glide.isDone(time) || raw <= _min || raw >= _max;
  }
}
