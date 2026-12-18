import 'package:bird_core/bird_core.dart';
import 'package:ladybird/ladybird.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rubisco_browser/features/extensions/extension_toolbar.dart';
import 'package:rubisco_browser/features/mobile/extensions/mobile_extension_icon.dart';
import 'package:rubisco_browser/features/mobile/extensions/mobile_extension_install.dart';
import 'package:rubisco_browser/features/mobile/mobile_actions.dart';
import 'package:rubisco_browser/features/mobile/settings/settings_widgets.dart';
import 'package:rubisco_browser/features/mobile/theme/mobile_theme.dart';
import 'package:rubisco_browser/features/mobile/widgets/mobile_overlays.dart';

const String _addonsForAndroid = 'https://addons.mozilla.org/android/';

/// Adding extensions, and managing those there are.
class MobileExtensionsPage extends ConsumerStatefulWidget {
  const MobileExtensionsPage({super.key});

  @override
  ConsumerState<MobileExtensionsPage> createState() =>
      _MobileExtensionsPageState();
}

class _MobileExtensionsPageState extends ConsumerState<MobileExtensionsPage> {
  final TextEditingController _input = TextEditingController();
  bool _busy = false;
  ExtensionOutcome? _outcome;

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  Future<void> _add() async {
    final input = _input.text.trim();
    if (input.isEmpty || _busy) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _busy = true;
      _outcome = null;
    });
    final outcome = await addExtension(
      ref.read(extensionServiceProvider),
      input,
    );
    if (!mounted) return;
    if (!outcome.failed) _input.clear();
    setState(() {
      _busy = false;
      _outcome = outcome;
    });
  }

  Future<void> _showDetails(InstalledExtensionInfo extension) async {
    final service = ref.read(extensionServiceProvider);
    final action = service.actions
        .where((a) => a.extensionId == extension.id)
        .firstOrNull;
    final viewId = activeViewId(ref);

    final choice = await showMobileSheet<String>(
      context: context,
      builder: (context) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 18),
            leading: MobileExtensionIcon(state: action?.stateFor(viewId)),
            title: Text(extension.name),
            subtitle: Text('Version ${extension.version}'),
          ),
          if (extension.loadError case final error?)
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 0, 18, 8),
              child: Text(
                error,
                style: TextStyle(color: context.mobile.danger),
              ),
            ),
          const Divider(),
          if (action != null && extension.enabled && viewId != null)
            MobileMenuRow(
              icon: Icons.open_in_browser_rounded,
              label: 'Open',
              onTap: () => Navigator.of(context).pop('open'),
            ),
          if (action != null && action.hasOptionsPage && viewId != null)
            MobileMenuRow(
              icon: Icons.tune_rounded,
              label: 'Extension settings',
              onTap: () => Navigator.of(context).pop('options'),
            ),
          MobileMenuRow(
            icon: Icons.delete_outline_rounded,
            label: 'Remove',
            onTap: () => Navigator.of(context).pop('remove'),
          ),
        ],
      ),
    );
    if (!mounted || choice == null) return;

    switch (choice) {
      case 'open':
        // Its popup, if it has one, is shown when the engine opens it.
        pressExtensionAction(ref, action!);
        closeMobileOverlays(Navigator.of(context, rootNavigator: true));
      case 'options':
        LadybirdExtensions.instance.openOptionsPage(viewId!, extension.id);
        closeMobileOverlays(Navigator.of(context, rootNavigator: true));
      case 'remove':
        final agreed = await confirmMobileAction(
          context: context,
          title: 'Remove ${extension.name}?',
          message: 'The extension and what it saved are deleted.',
          confirm: 'Remove',
        );
        if (agreed) {
          service.remove(extension.id);
          setState(
            () => _outcome = (
              message: 'Removed ${extension.name}',
              failed: false,
            ),
          );
        }
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.mobile;
    final extensions = ref.watch(installedExtensionsProvider);

    return SettingsScreen(
      title: 'Extensions',
      children: [
        SettingsGroup(
          title: 'Add an extension',
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 8, 10, 8),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _input,
                      enabled: !_busy,
                      autocorrect: false,
                      keyboardType: TextInputType.url,
                      textInputAction: TextInputAction.go,
                      onSubmitted: (_) => _add(),
                      decoration: const InputDecoration(
                        border: InputBorder.none,
                        hintText: 'Add-on link or name',
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: _busy ? null : _add,
                    child: const Text('Add'),
                  ),
                ],
              ),
            ),
            SettingsRow(
              icon: Icons.travel_explore_rounded,
              title: 'Find add-ons',
              subtitle:
                  'On an add-on’s page, open the menu and choose '
                  '“Add extension”.',
              onTap: () => openInNewTab(context, _addonsForAndroid),
            ),
          ],
        ),
        if (_busy)
          const Padding(
            padding: EdgeInsets.fromLTRB(8, 0, 8, 18),
            child: LinearProgressIndicator(),
          ),
        if (_outcome case final outcome?)
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 18),
            child: Text(
              outcome.message,
              style: TextStyle(
                color: outcome.failed ? colors.danger : colors.text,
              ),
            ),
          ),
        extensions.when(
          loading: () => const Center(
            child: Padding(
              padding: EdgeInsets.all(24),
              child: CircularProgressIndicator.adaptive(),
            ),
          ),
          error: (error, _) => Padding(
            padding: const EdgeInsets.all(8),
            child: Text(
              'Extensions are unavailable: $error',
              style: TextStyle(color: colors.danger),
            ),
          ),
          data: (list) => list.isEmpty
              ? Padding(
                  padding: const EdgeInsets.all(8),
                  child: Text(
                    'No extensions yet',
                    style: TextStyle(color: colors.textSecondary),
                  ),
                )
              : SettingsGroup(
                  title: 'Installed',
                  children: [
                    for (final extension in list)
                      SettingsRow(
                        key: ValueKey(extension.id),
                        leading: const MobileExtensionIcon(),
                        title: extension.name,
                        subtitle: extension.version,
                        onTap: () => _showDetails(extension),
                        trailing: Switch(
                          value: extension.enabled,
                          onChanged: (enabled) => ref
                              .read(extensionServiceProvider)
                              .setEnabled(extension.id, enabled: enabled),
                        ),
                      ),
                  ],
                ),
        ),
      ],
    );
  }
}
