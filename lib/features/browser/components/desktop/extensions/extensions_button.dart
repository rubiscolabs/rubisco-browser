import 'package:bird_core/bird_core.dart';
import 'package:bird_ui/bird_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:rubisco_browser/features/extensions/extension_popup.dart';
import 'package:rubisco_browser/features/extensions/extension_prompt_host.dart';
import 'package:rubisco_browser/features/extensions/install_prompt_dialog.dart';
import 'package:rubisco_browser/features/extensions/extension_toolbar.dart';
import 'package:rubisco_browser/features/extensions/extensions_menu.dart';
import 'package:rubisco_browser/features/extensions/extensions_panel.dart';

/// What hangs from the extensions button.
enum _Showing { menu, manage, popup }

/// The toolbar's extensions button, as in Firefox: every extension with a
/// button is in its menu, where it can be used, or pinned to the toolbar.
class ExtensionsButton extends ConsumerStatefulWidget {
  const ExtensionsButton({super.key});

  @override
  ConsumerState<ExtensionsButton> createState() => _ExtensionsButtonState();
}

class _ExtensionsButtonState extends ConsumerState<ExtensionsButton> {
  final OverlayPortalController _overlayController = OverlayPortalController();
  _Showing _showing = _Showing.menu;

  void _show(_Showing showing) {
    setState(() => _showing = showing);
    if (!_overlayController.isShowing) _overlayController.show();
  }

  Widget _buildPanel(BuildContext context) => switch (_showing) {
    _Showing.menu => ExtensionsMenu(
      onManage: () => _show(_Showing.manage),
      onClose: _overlayController.hide,
    ),
    _Showing.manage => ExtensionsPanel(onClose: _overlayController.hide),
    _Showing.popup => ExtensionPopup(
      key: ValueKey(ref.read(extensionPopupProvider)?.viewId),
      onClose: _overlayController.hide,
    ),
  };

  @override
  Widget build(BuildContext context) {
    // The popup of an extension with no button on the toolbar hangs from here.
    ref.listen(extensionPopupProvider, (previous, next) {
      if (next == null) {
        if (_showing == _Showing.popup && _overlayController.isShowing) {
          _overlayController.hide();
        }
        return;
      }
      if (previous?.viewId == next.viewId) return;
      final pinned = ref
          .read(extensionActionsProvider)
          .value
          ?.any((a) => a.extensionId == next.extensionId && a.pinned);
      if (pinned ?? false) return;
      if (!isToolbarOfKeyWindow(context, ref)) return;
      _show(_Showing.popup);
    });

    return ExtensionPromptHost(
      isActive: (context) => isToolbarOfKeyWindow(context, ref),
      showInstall: showInstallPrompt,
      showPermission: showPermissionPrompt,
      showNotice: showExtensionNotice,
      child: BirdPopover(
        controller: _overlayController,
        align: BirdPopoverAlign.end,
        popoverBuilder: _buildPanel,
        child: BirdToolbarButton(
          glyph: BirdGlyph.extension,
          tooltip: 'Extensions',
          onPressed: () => _overlayController.isShowing
              ? _overlayController.hide()
              : _show(_Showing.menu),
        ),
      ),
    );
  }
}
