import 'dart:async';
import 'dart:math' as math;

import 'package:bird_core/bird_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ladybird/ladybird.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rubisco_browser/features/mobile/theme/mobile_theme.dart';

const double _minimumPopupHeight = 240;

/// Shows the popup the engine opened in a sheet from the bottom of the screen.
/// The sheet goes when the popup does.
Future<void> showMobileExtensionPopup(BuildContext context) async {
  await showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    useSafeArea: true,
    // A drag on the page is the page's, to scroll with.
    enableDrag: false,
    builder: (context) => const _PopupSheet(),
  );
}

class _PopupSheet extends ConsumerStatefulWidget {
  const _PopupSheet();

  @override
  ConsumerState<_PopupSheet> createState() => _PopupSheetState();
}

class _PopupSheetState extends ConsumerState<_PopupSheet> {
  late final LadybirdController _controller;
  late final int _viewId;
  late final String _name;
  bool _closed = false;

  @override
  void initState() {
    super.initState();
    final popup = ref.read(extensionPopupProvider)!;
    _viewId = popup.viewId;
    _name =
        ref
            .read(extensionActionsProvider)
            .value
            ?.where((a) => a.extensionId == popup.extensionId)
            .firstOrNull
            ?.name ??
        '';
    _controller = LadybirdController.fromExistingViewId(viewId: _viewId);
    // Extensions' popups close themselves once they have done their job.
    _controller.onCloseRequested = _close;
  }

  @override
  void dispose() {
    // The engine's popup goes with its view, so it is told first.
    LadybirdExtensions.instance.popupDismissed(_viewId);
    _controller.dispose();
    super.dispose();
  }

  void _close() {
    if (_closed || !mounted) return;
    _closed = true;
    final route = ModalRoute.of(context);
    if (route == null) return;
    // It slides away where nothing is over it.
    if (route.isCurrent) {
      Navigator.of(context).pop();
    } else {
      Navigator.of(context).removeRoute(route);
    }
  }

  @override
  Widget build(BuildContext context) {
    // The engine closing the popup closes the sheet.
    ref.listen(extensionPopupProvider, (_, next) {
      if (next == null || next.viewId != _viewId) _close();
    });
    final popup = ref.watch(extensionPopupProvider);
    final ready = popup?.ready ?? false;

    final media = MediaQuery.of(context);
    final keyboard = media.viewInsets.bottom;
    final room = math.max(
      _minimumPopupHeight,
      math.min(media.size.height * 0.75, media.size.height - keyboard - 140),
    );
    final contentHeight = popup?.height.toDouble();
    final height = (contentHeight ?? room).clamp(_minimumPopupHeight, room);

    return Padding(
      padding: EdgeInsets.only(
        bottom: math.max(keyboard, media.viewPadding.bottom),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 10, 8, 6),
            child: Row(
              children: [
                const Icon(Icons.extension_outlined, size: 22),
                const SizedBox(width: 14),
                Expanded(
                  child: Text(
                    _name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w500,
                      color: context.mobile.text,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Close',
                  icon: const Icon(Icons.close),
                  onPressed: _close,
                ),
              ],
            ),
          ),
          SizedBox(
            height: height,
            width: double.infinity,
            child: Stack(
              fit: StackFit.expand,
              children: [
                Opacity(
                  opacity: ready ? 1 : 0,
                  child: LadybirdView(controller: _controller),
                ),
                if (!ready)
                  const Center(child: CircularProgressIndicator.adaptive()),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
