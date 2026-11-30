import 'package:flutter/widgets.dart';

import '../models/page_crash.dart';

/// What a view shows in place of a page whose process crashed: a torn page,
/// what happened to which site, and a button that brings it back.
class PageCrashScreen extends StatefulWidget {
  const PageCrashScreen({
    required this.crash,
    required this.brightness,
    required this.onReload,
    super.key,
  });

  final PageCrash crash;
  final Brightness brightness;
  final VoidCallback onReload;

  @override
  State<PageCrashScreen> createState() => _PageCrashScreenState();
}

class _PageCrashScreenState extends State<PageCrashScreen> {
  /// The screen stays until the page paints again, which takes a moment.
  bool _reloading = false;

  @override
  void didUpdateWidget(PageCrashScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    // It crashed again.
    if (!identical(oldWidget.crash, widget.crash)) _reloading = false;
  }

  void _reload() {
    setState(() => _reloading = true);
    widget.onReload();
  }

  @override
  Widget build(BuildContext context) {
    final colors = widget.brightness == Brightness.dark
        ? _CrashColors.dark
        : _CrashColors.light;
    final host = Uri.tryParse(widget.crash.url)?.host ?? '';
    final site = host.isEmpty ? 'this page' : host;
    final text = TextStyle(
      color: colors.secondary,
      fontSize: 14,
      height: 1.45,
      fontWeight: FontWeight.w400,
      decoration: TextDecoration.none,
    );

    // Opaque, so that nothing reaches the empty page underneath.
    return ColoredBox(
      color: colors.background,
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(32),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 360),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                CustomPaint(
                  size: const Size(88, 104),
                  painter: _TornPagePainter(colors),
                ),
                const SizedBox(height: 28),
                Text(
                  widget.crash.exceededMemoryLimit
                      ? 'This page used too much memory'
                      : 'This page crashed',
                  textAlign: TextAlign.center,
                  style: text.copyWith(
                    color: colors.primary,
                    fontSize: 22,
                    height: 1.25,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  widget.crash.exceededMemoryLimit
                      ? 'It was closed while showing $site.'
                      : 'Something went wrong while showing $site. '
                            'Reloading usually brings it back.',
                  textAlign: TextAlign.center,
                  style: text,
                ),
                const SizedBox(height: 24),
                Semantics(
                  button: true,
                  enabled: !_reloading,
                  child: MouseRegion(
                    cursor: _reloading
                        ? SystemMouseCursors.basic
                        : SystemMouseCursors.click,
                    child: GestureDetector(
                      onTap: _reloading ? null : _reload,
                      child: AnimatedOpacity(
                        opacity: _reloading ? 0.55 : 1,
                        duration: const Duration(milliseconds: 150),
                        child: DecoratedBox(
                          decoration: ShapeDecoration(
                            color: colors.accent,
                            shape: const StadiumBorder(),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 28,
                              vertical: 11,
                            ),
                            child: Text(
                              _reloading ? 'Reloading…' : 'Reload',
                              style: text.copyWith(
                                color: colors.onAccent,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 22),
                Text(
                  widget.crash.url,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: text.copyWith(
                    color: colors.secondary.withValues(alpha: 0.7),
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _CrashColors {
  const _CrashColors({
    required this.background,
    required this.paper,
    required this.line,
    required this.primary,
    required this.secondary,
    required this.accent,
    required this.onAccent,
  });

  static const dark = _CrashColors(
    background: Color(0xFF1F1F1F),
    paper: Color(0xFF2D2E31),
    line: Color(0xFF5F6368),
    primary: Color(0xFFE3E3E3),
    secondary: Color(0xFFA8ABB0),
    accent: Color(0xFFA8C7FA),
    onAccent: Color(0xFF062E6F),
  );

  static const light = _CrashColors(
    background: Color(0xFFFFFFFF),
    paper: Color(0xFFF1F3F4),
    line: Color(0xFFBDC1C6),
    primary: Color(0xFF1F1F1F),
    secondary: Color(0xFF5F6368),
    accent: Color(0xFF0B57D0),
    onAccent: Color(0xFFFFFFFF),
  );

  final Color background;
  final Color paper;
  final Color line;
  final Color primary;
  final Color secondary;
  final Color accent;
  final Color onAccent;
}

/// A sheet with a folded corner, torn across and pulled apart.
class _TornPagePainter extends CustomPainter {
  const _TornPagePainter(this.colors);

  final _CrashColors colors;

  static const double _corner = 10;
  static const double _fold = 24;

  // Where the tear crosses the sheet, as fractions of its width and height.
  static const List<Offset> _tear = [
    Offset(0, 0.56),
    Offset(0.17, 0.49),
    Offset(0.33, 0.58),
    Offset(0.52, 0.47),
    Offset(0.68, 0.56),
    Offset(0.84, 0.48),
    Offset(1, 0.53),
  ];

  @override
  void paint(Canvas canvas, Size size) {
    final width = size.width;
    final height = size.height;
    final tear = [
      for (final point in _tear) Offset(point.dx * width, point.dy * height),
    ];

    final fill = Paint()..color = colors.paper;
    final stroke = Paint()
      ..color = colors.line
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeJoin = StrokeJoin.round;
    final writing = Paint()
      ..color = colors.line
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round;

    final top = Path()
      ..moveTo(tear.first.dx, tear.first.dy)
      ..lineTo(0, _corner)
      ..quadraticBezierTo(0, 0, _corner, 0)
      ..lineTo(width - _fold, 0)
      ..lineTo(width, _fold)
      ..lineTo(tear.last.dx, tear.last.dy);
    for (final point in tear.reversed) {
      top.lineTo(point.dx, point.dy);
    }
    top.close();

    final bottom = Path()..moveTo(tear.first.dx, tear.first.dy);
    for (final point in tear.skip(1)) {
      bottom.lineTo(point.dx, point.dy);
    }
    bottom
      ..lineTo(width, height - _corner)
      ..quadraticBezierTo(width, height, width - _corner, height)
      ..lineTo(_corner, height)
      ..quadraticBezierTo(0, height, 0, height - _corner)
      ..close();

    canvas.save();
    canvas.translate(0, -4);
    canvas.drawPath(top, fill);
    canvas.drawPath(top, stroke);
    canvas.drawPath(
      Path()
        ..moveTo(width - _fold, 0)
        ..lineTo(width - _fold, _fold)
        ..lineTo(width, _fold),
      stroke,
    );
    canvas.drawLine(const Offset(16, 24), Offset(width * 0.48, 24), writing);
    canvas.drawLine(const Offset(16, 39), Offset(width - 18, 39), writing);
    canvas.restore();

    // The lower half has slipped.
    canvas.save();
    canvas.translate(width / 2, height * 0.78);
    canvas.rotate(0.06);
    canvas.translate(-width / 2 + 3, -height * 0.78 + 6);
    canvas.drawPath(bottom, fill);
    canvas.drawPath(bottom, stroke);
    canvas.drawLine(
      Offset(16, height * 0.72),
      Offset(width - 22, height * 0.72),
      writing,
    );
    canvas.drawLine(
      Offset(16, height * 0.85),
      Offset(width * 0.56, height * 0.85),
      writing,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_TornPagePainter oldDelegate) =>
      !identical(oldDelegate.colors, colors);
}
