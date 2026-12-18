import 'package:ladybird/ladybird.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rubisco_browser/features/extensions/extension_icon_image.dart';
import 'package:rubisco_browser/features/mobile/theme/mobile_theme.dart';

/// An extension's icon as its button shows it, with the button's badge.
class MobileExtensionIcon extends StatelessWidget {
  const MobileExtensionIcon({this.state, this.size = 24, super.key});

  final ExtensionActionState? state;
  final double size;

  @override
  Widget build(BuildContext context) {
    final fallback = Icon(
      Icons.extension_outlined,
      size: size,
      color: context.mobile.textSecondary,
    );
    final icon = ExtensionIconImage(
      icon: state?.icon,
      size: size,
      fallback: fallback,
    );

    final badge = state?.badgeText ?? '';
    final colour = state?.badgeBackground;
    final background = colour == null || colour.length < 4
        ? null
        : Color.fromARGB(colour[3], colour[0], colour[1], colour[2]);
    return Badge(
      isLabelVisible: badge.isNotEmpty,
      label: Text(badge),
      backgroundColor: background,
      textColor: background == null
          ? null
          : (background.computeLuminance() > 0.45
                ? Colors.black
                : Colors.white),
      child: icon,
    );
  }
}
