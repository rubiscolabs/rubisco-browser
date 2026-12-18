import 'package:bird_core/bird_core.dart';
import 'package:bird_ui/bird_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ladybird/ladybird.dart';
import 'package:rubisco_browser/features/extensions/extension_toolbar.dart';

/// Every extension that has a button: press one to use it, or pin it to the
/// toolbar.
class ExtensionsMenu extends ConsumerWidget {
  const ExtensionsMenu({
    required this.onManage,
    required this.onClose,
    super.key,
  });

  final VoidCallback onManage;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final actions = [
      for (final action
          in ref.watch(extensionActionsProvider).value ??
              const <ExtensionAction>[])
        if (!action.isSidebar) action,
    ];
    final viewId = activeViewId(ref);

    return BirdPanel(
      width: 320,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const BirdPanelHeader('Extensions'),
          if (actions.isEmpty)
            const BirdPlaceholder(
              'No extensions with a button are turned on.',
              padding: EdgeInsets.fromLTRB(14, 12, 14, 12),
            )
          else
            Flexible(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 360),
                child: ListView(
                  shrinkWrap: true,
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  children: [
                    for (final action in actions)
                      _row(context, ref, action, viewId),
                  ],
                ),
              ),
            ),
          const BirdSeparator(),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: BirdListRow(
              leading: const BirdIcon(BirdGlyph.gear),
              title: 'Manage extensions',
              onPressed: onManage,
            ),
          ),
        ],
      ),
    );
  }

  Widget _row(
    BuildContext context,
    WidgetRef ref,
    ExtensionAction action,
    int? viewId,
  ) {
    final state = action.stateFor(viewId);
    final isPinned = action.pinned;

    return BirdListRow(
      enabled: state.enabled,
      leading: ExtensionActionIcon(state: state),
      title: action.name,
      trailing: BirdToolbarButton(
        glyph: isPinned ? BirdGlyph.pinFilled : BirdGlyph.pin,
        tooltip: isPinned ? 'Unpin from toolbar' : 'Pin to toolbar',
        size: 28,
        iconSize: 14,
        color: isPinned ? context.bird.link : null,
        onPressed: () => LadybirdExtensions.instance.setPinned(
          action.extensionId,
          pinned: !isPinned,
        ),
      ),
      onPressed: () {
        pressExtensionAction(ref, action);
        onClose();
      },
    );
  }
}
