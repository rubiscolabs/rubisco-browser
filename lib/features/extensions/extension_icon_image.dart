import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:ladybird/ladybird.dart';

/// An extension's icon, which the engine decoded and gave as pixels.
class ExtensionIconImage extends StatefulWidget {
  const ExtensionIconImage({
    required this.icon,
    required this.size,
    required this.fallback,
    super.key,
  });

  final ExtensionIcon? icon;
  final double size;

  /// What shows where there is no icon, or until it is ready.
  final Widget fallback;

  @override
  State<ExtensionIconImage> createState() => _ExtensionIconImageState();
}

class _ExtensionIconImageState extends State<ExtensionIconImage> {
  ui.Image? _image;
  Object? _decoding;

  @override
  void initState() {
    super.initState();
    _decode();
  }

  @override
  void didUpdateWidget(ExtensionIconImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.icon, widget.icon)) _decode();
  }

  void _decode() {
    final icon = widget.icon;
    if (icon == null || icon.width <= 0 || icon.height <= 0) {
      _image?.dispose();
      _image = null;
      _decoding = null;
      return;
    }
    final token = _decoding = Object();
    ui.decodeImageFromPixels(
      icon.rgba,
      icon.width,
      icon.height,
      ui.PixelFormat.rgba8888,
      (image) {
        if (!mounted || _decoding != token) {
          image.dispose();
          return;
        }
        setState(() {
          _image?.dispose();
          _image = image;
        });
      },
    );
  }

  @override
  void dispose() {
    _decoding = null;
    _image?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final image = _image;
    if (image == null) return widget.fallback;
    return SizedBox.square(
      dimension: widget.size,
      child: RawImage(
        image: image,
        fit: BoxFit.contain,
        filterQuality: FilterQuality.medium,
      ),
    );
  }
}
