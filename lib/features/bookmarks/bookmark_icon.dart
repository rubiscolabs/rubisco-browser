import 'dart:convert';

import 'package:bird_core/bird_core.dart';
import 'package:bird_ui/bird_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

// One image per favicon: decoding again on every rebuild would make them
// flicker while things are dragged about.
final Map<String, MemoryImage?> _images = {};

MemoryImage? _image(String encoded) => _images.putIfAbsent(encoded, () {
  try {
    final bytes = base64Decode(encoded);
    return bytes.isEmpty ? null : MemoryImage(bytes);
  } on FormatException {
    return null;
  }
});

/// A folder, or a page's favicon.
class BookmarkIcon extends ConsumerWidget {
  const BookmarkIcon(this.node, {super.key, this.size = 14, this.color});

  final BookmarkNode node;
  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final node = this.node;
    if (node is! BookmarkLink) {
      return BirdIcon(BirdGlyph.folder, size: size, color: color);
    }

    final fallback = BirdIcon(BirdGlyph.globe, size: size, color: color);
    final encoded = ref.read(bookmarkStoreProvider).favicon(node.faviconHash);
    final image = encoded == null ? null : _image(encoded);
    if (image == null) return fallback;
    return Image(
      image: image,
      width: size,
      height: size,
      fit: BoxFit.contain,
      gaplessPlayback: true,
      errorBuilder: (context, error, stackTrace) => fallback,
    );
  }
}
