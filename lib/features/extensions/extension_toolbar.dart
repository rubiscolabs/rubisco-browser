import 'package:bird_core/bird_core.dart';
import 'package:bird_ui/bird_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ladybird/ladybird.dart';
import 'package:rubisco_browser/features/extensions/extension_icon_image.dart';
import 'package:rubisco_browser/features/windows/window_scope.dart';
import 'package:rubisco_browser/features/windows/window_system.dart';

/// What the toolbar's own buttons and the extensions menu share.

/// The tab the extensions' buttons are for: the one showing in the window the
/// user is in.
int? activeViewId(WidgetRef ref) =>
    ref.read(browserSessionProvider).focusedTabId;

/// Does what pressing an extension's button does: the engine opens its popup,
/// which is then shown, or tells the extension.
void pressExtensionAction(WidgetRef ref, ExtensionAction action) {
  final viewId = activeViewId(ref);
  if (viewId == null) return;
  if (!action.stateFor(viewId).enabled) return;
  LadybirdExtensions.instance.clickAction(viewId, action.extensionId);
}

/// Whether this widget's window is the one to answer something the whole app
/// heard, such as an extension asking for its popup. Every window has its own
/// toolbar, and one popup is wanted.
bool isToolbarOfKeyWindow(BuildContext context, WidgetRef ref) {
  final scope = context.getInheritedWidgetOfExactType<BrowserWindowScope>();
  if (scope == null) return true;
  return ref.read(windowSystemProvider).isKeyWindow(scope.windowId);
}

/// An extension's button icon, as it set it, with its badge.
class ExtensionActionIcon extends StatelessWidget {
  const ExtensionActionIcon({required this.state, super.key});

  final ExtensionActionState state;

  @override
  Widget build(BuildContext context) {
    const fallback = BirdIcon(BirdGlyph.extension, size: 17);
    final badge = state.badgeText;
    final badgeColor = state.badgeBackground;
    final background = badgeColor == null || badgeColor.length < 4
        ? null
        : Color.fromARGB(
            badgeColor[3],
            badgeColor[0],
            badgeColor[1],
            badgeColor[2],
          );

    return BirdBadge(
      label: badge,
      color: background,
      // Words an extension's own colour can be read under.
      textColor: background == null
          ? null
          : (background.computeLuminance() > 0.45
                ? const Color(0xFF000000)
                : const Color(0xFFFFFFFF)),
      child: Opacity(
        opacity: state.enabled ? 1 : 0.4,
        child: ExtensionIconImage(
          icon: state.icon,
          size: 18,
          fallback: fallback,
        ),
      ),
    );
  }
}
