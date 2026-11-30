import 'package:bird_core/bird_core.dart';
import 'package:bird_ui/bird_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:rubisco_browser/features/browser/components/find/find_bar.dart';
import 'package:rubisco_browser/features/browser/components/browser_window.dart';
import 'package:rubisco_browser/features/browser/shortcuts/window_shortcuts.dart';
import 'package:rubisco_browser/features/passkeys/passkey_prompts.dart';
import 'package:rubisco_browser/features/browser/components/desktop/omnibox/omnibox_url_text.dart';
import 'package:rubisco_browser/features/browser/components/desktop/site_info/picture_in_picture_button.dart';
import 'package:rubisco_browser/features/browser/components/desktop/site_info/site_info_button.dart';
import 'package:rubisco_browser/features/browser/state/fullscreen_mode.dart';
import 'package:rubisco_browser/features/windows/browser_shell.dart';
import 'package:rubisco_browser/features/windows/window_scope.dart';
import 'package:ladybird/ladybird.dart';

/// What a popup window shows: one page, with no tabs and nowhere to type an
/// address. It does say where the page is, since a popup is often where a
/// password gets typed.
class PopupWindowScreen extends ConsumerStatefulWidget {
  const PopupWindowScreen({required this.viewId, super.key});

  final int viewId;

  @override
  ConsumerState<PopupWindowScreen> createState() => _PopupWindowScreenState();
}

class _PopupWindowScreenState extends ConsumerState<PopupWindowScreen>
    with WindowShortcuts, PasskeyPrompts {
  late int _windowId;

  @override
  int get shortcutWindowId => _windowId;

  @override
  int get shortcutViewId => widget.viewId;

  @override
  int get passkeyViewId => widget.viewId;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _windowId = BrowserWindowScope.of(context);
  }

  @override
  Widget build(BuildContext context) {
    final tab = ref.watch(browserTabProvider(widget.viewId));
    if (tab == null) return const SizedBox.shrink();
    final isFullscreen = ref.watch(
      browserFullscreenModeControllerProvider(_windowId),
    );

    return ColoredBox(
      color: context.bird.frame,
      child: Column(
        children: [
          if (!isFullscreen) _PopupLocationBar(tab: tab),
          Expanded(
            child: FindBarLayer(
              tab: tab,
              child: BrowserWindow(
                key: BrowserWindow.keyFor(_windowId, widget.viewId),
                viewId: widget.viewId,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _PopupLocationBar extends StatelessWidget {
  const _PopupLocationBar({required this.tab});

  final LadybirdController tab;

  @override
  Widget build(BuildContext context) {
    return Container(
      color: context.bird.toolbar,
      height: BrowserShell.popupLocationBarHeight,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: context.bird.field,
            borderRadius: BorderRadius.circular(BirdRadius.control),
          ),
          child: Row(
            children: [
              SizedBox(
                width: kSiteInfoButtonWidth,
                child: Center(child: SiteInfoButton(tab: tab)),
              ),
              Expanded(
                child: ValueListenableBuilder<String>(
                  valueListenable: tab.urlNotifier,
                  builder: (context, url, _) => Text.rich(
                    styledUrlSpan(context, url),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
              PictureInPictureButton(tab: tab),
              const SizedBox(width: 8),
            ],
          ),
        ),
      ),
    );
  }
}
