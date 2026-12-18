import 'dart:async';

import 'package:bird_core/bird_core.dart';
import 'package:bird_ui/bird_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ladybird/ladybird.dart';
import 'package:rubisco_browser/features/extensions/extension_popup.dart';
import 'package:rubisco_browser/features/extensions/extension_toolbar.dart';

/// The buttons of the extensions the user pinned to the toolbar. The others
/// are in the extensions menu.
class ExtensionActionButtons extends ConsumerWidget {
  const ExtensionActionButtons({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final actions = ref.watch(extensionActionsProvider).value ?? const [];
    // The tab showing changes what a button shows, so this follows it.
    ref.watch(browserSessionProvider.select((session) => session.focusedTabId));
    final shown = [
      for (final action in actions)
        if (action.pinned && !action.isSidebar) action,
    ];
    if (shown.isEmpty) return const SizedBox.shrink();

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final action in shown)
          _PinnedButton(key: ValueKey(action.extensionId), action: action),
      ],
    );
  }
}

class _PinnedButton extends ConsumerStatefulWidget {
  const _PinnedButton({required this.action, super.key});

  final ExtensionAction action;

  @override
  ConsumerState<_PinnedButton> createState() => _PinnedButtonState();
}

class _PinnedButtonState extends ConsumerState<_PinnedButton> {
  final OverlayPortalController _overlay = OverlayPortalController();

  void _showMenu(Offset at) {
    final viewId = activeViewId(ref);
    final id = widget.action.extensionId;
    final items = viewId == null
        ? const <ExtensionMenuItemInfo>[]
        : LadybirdExtensions.instance.buttonMenu(viewId, id);
    unawaited(
      showBirdMenu(context, at, [
        for (final item in items)
          if (item.type != 'separator')
            BirdMenuItem(
              item.title,
              onSelected: item.enabled
                  ? () => LadybirdExtensions.instance.clickMenuItem(
                      viewId!,
                      item.id,
                    )
                  : null,
            ),
        if (widget.action.hasOptionsPage && viewId != null)
          BirdMenuItem(
            'Manage extension',
            onSelected: () =>
                LadybirdExtensions.instance.openOptionsPage(viewId, id),
          ),
        BirdMenuItem(
          'Unpin from toolbar',
          onSelected: () =>
              LadybirdExtensions.instance.setPinned(id, pinned: false),
        ),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    // The popup of this extension shows from this button.
    ref.listen(extensionPopupProvider, (previous, next) {
      if (next == null) {
        if (_overlay.isShowing) _overlay.hide();
      } else if (previous?.viewId != next.viewId &&
          next.extensionId == widget.action.extensionId &&
          isToolbarOfKeyWindow(context, ref)) {
        _overlay.show();
      }
    });

    final action = widget.action;
    final state = action.stateFor(activeViewId(ref));

    return BirdPopover(
      controller: _overlay,
      align: BirdPopoverAlign.end,
      popoverBuilder: (context) => ExtensionPopup(onClose: _overlay.hide),
      child: BirdToolbarButton(
        tooltip: state.title.isEmpty ? action.name : state.title,
        // A disabled extension still has its menu.
        onSecondaryTapDown: (details) => _showMenu(details.globalPosition),
        onPressed: state.enabled
            ? () {
                if (_overlay.isShowing) {
                  _overlay.hide();
                } else {
                  pressExtensionAction(ref, action);
                }
              }
            : null,
        icon: ExtensionActionIcon(state: state),
      ),
    );
  }
}
