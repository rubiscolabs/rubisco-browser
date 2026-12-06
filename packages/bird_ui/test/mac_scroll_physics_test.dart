import 'package:bird_ui/bird_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a strong flick glides on the macOS curve and ends', () {
    final glide = MacMomentumSimulation(position: 0, velocity: 3000);
    // Early on the speed falls by 0.975 every 8 ms.
    expect(glide.dx(0.0084) / glide.dx(0.0), closeTo(0.975, 0.005));
    expect(glide.x(glide.duration), greaterThan(300));
    expect(glide.duration, inInclusiveRange(1.0, 2.5));
    expect(glide.isDone(glide.duration), isTrue);
    expect(glide.isDone(0.1), isFalse);
    // Never goes backwards.
    var last = 0.0;
    for (var t = 0.0; t <= glide.duration; t += 0.01) {
      final x = glide.x(t);
      expect(x, greaterThanOrEqualTo(last));
      last = x;
    }
  });

  test('a flick the other way glides the other way', () {
    final glide = MacMomentumSimulation(position: 100, velocity: -1500);
    expect(glide.x(glide.duration), lessThan(0));
  });

  test('a slow glide settles sooner than the strong tail', () {
    final slow = MacMomentumSimulation(position: 0, velocity: 100);
    expect(slow.duration, lessThan(0.5));
  });

  test('physics clamp at the edges and ignore a gentle touch', () {
    const physics = MacScrollPhysics();
    final metrics = FixedScrollMetrics(
      minScrollExtent: 0,
      maxScrollExtent: 200,
      pixels: 150,
      viewportDimension: 600,
      axisDirection: AxisDirection.down,
      devicePixelRatio: 2,
    );
    expect(physics.createBallisticSimulation(metrics, 10), isNull);
    final sim = physics.createBallisticSimulation(metrics, 4000)!;
    expect(sim.x(5), 200);
    expect(sim.isDone(5), isTrue);
  });
}
