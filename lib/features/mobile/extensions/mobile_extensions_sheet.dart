import 'package:bird_core/bird_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ladybird/ladybird.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rubisco_browser/features/extensions/extension_toolbar.dart';
import 'package:rubisco_browser/features/mobile/extensions/mobile_extension_icon.dart';
import 'package:rubisco_browser/features/mobile/extensions/mobile_extensions_page.dart';
import 'package:rubisco_browser/features/mobile/theme/mobile_theme.dart';
import 'package:rubisco_browser/features/mobile/widgets/mobile_overlays.dart';

/// The extensions that have a button, from the browser's menu: pressing one
/// does what its toolbar button would. Its popup, if it has one, is shown by
/// the browser when the engine opens it.
Future<void> showMobileExtensionsSheet(BuildContext context) async {
  final manage = await showMobileSheet<bool>(
    context: context,
    builder: (context) => const _ExtensionsList(),
  );
  if (manage != true || !context.mounted) return;
  await pushMobilePage<void>(context, const MobileExtensionsPage());
}

class _ExtensionsList extends ConsumerWidget {
  const _ExtensionsList();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final actions = [
      for (final action
          in ref.watch(extensionActionsProvider).value ??
              const <ExtensionAction>[])
        if (!action.isSidebar) action,
    ];
    final viewId = activeViewId(ref);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (actions.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 4, 18, 14),
            child: Text(
              'No extensions with a button are turned on.',
              style: TextStyle(color: context.mobile.textSecondary),
            ),
          )
        else
          for (final action in actions)
            ListTile(
              enabled: action.stateFor(viewId).enabled,
              contentPadding: const EdgeInsets.symmetric(horizontal: 18),
              leading: MobileExtensionIcon(state: action.stateFor(viewId)),
              title: Text(
                action.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              onTap: () {
                pressExtensionAction(ref, action);
                Navigator.of(context).pop();
              },
            ),
        const Divider(),
        MobileMenuRow(
          icon: Icons.settings_outlined,
          label: 'Manage extensions',
          onTap: () => Navigator.of(context).pop(true),
        ),
      ],
    );
  }
}
