import 'package:bird_core/bird_core.dart';
import 'package:bird_ui/bird_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ladybird/ladybird.dart';

/// The most room a popup may take, as in Firefox.
const _maxPopupSize = Size(800, 600);
const _minPopupSize = Size(120, 60);

/// The popup the engine opened: its page, in a view the engine made and keeps
/// for as long as the popup is open. The popup is as big as its content, up to
/// a limit, and stays hidden until it has something to show.
class ExtensionPopup extends ConsumerStatefulWidget {
  const ExtensionPopup({required this.onClose, super.key});

  final VoidCallback onClose;

  @override
  ConsumerState<ExtensionPopup> createState() => _ExtensionPopupState();
}

class _ExtensionPopupState extends ConsumerState<ExtensionPopup> {
  late final LadybirdController _controller;
  late final int _viewId;

  @override
  void initState() {
    super.initState();
    _viewId = ref.read(extensionPopupProvider)!.viewId;
    _controller = LadybirdController.fromExistingViewId(viewId: _viewId);
    // Extensions' popups close themselves once they have done their job.
    _controller.onCloseRequested = () {
      if (mounted) widget.onClose();
    };
  }

  @override
  void dispose() {
    // The engine's popup goes with its view, so it is told first.
    LadybirdExtensions.instance.popupDismissed(_viewId);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final popup = ref.watch(extensionPopupProvider);
    final size = popup == null
        ? _maxPopupSize
        : Size(
            popup.width.toDouble().clamp(
              _minPopupSize.width,
              _maxPopupSize.width,
            ),
            popup.height.toDouble().clamp(
              _minPopupSize.height,
              _maxPopupSize.height,
            ),
          );

    // Nothing of the popup shows until the engine says it may: not its page,
    // and not the card it sits on.
    return Offstage(
      offstage: !(popup?.ready ?? false),
      child: BirdPanel(
        width: size.width,
        height: size.height,
        child: LadybirdView(controller: _controller),
      ),
    );
  }
}
