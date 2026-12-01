import 'dart:async';
import 'package:bird_core/bird_core.dart';
import 'package:bird_ui/bird_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart' show Theme;
import 'package:rubisco_browser/features/browser/components/find/find_bar.dart';
import 'package:rubisco_browser/features/browser/components/browser_window.dart';
import 'package:rubisco_browser/features/browser/shortcuts/window_shortcuts.dart';
import 'package:rubisco_browser/features/passkeys/passkey_prompts.dart';
import 'package:rubisco_browser/features/browser/components/desktop/omnibox/omnibox_bar.dart';
import 'package:rubisco_browser/features/browser/components/desktop/tabs/tab_bar.dart';
import 'package:rubisco_browser/features/browser/components/desktop/tabs/tab_preview_capturer.dart';
import 'package:rubisco_browser/features/browser/components/desktop/tabs/vertical_tab_sidebar.dart';
import 'package:rubisco_browser/features/browser/state/fullscreen_mode.dart';
import 'package:rubisco_browser/features/browser/state/history_bitmap_cache.dart';
import 'package:rubisco_browser/features/browser/state/tab_layout_mode.dart';
import 'package:rubisco_browser/features/mobile/browser/mobile_browser_layout.dart';
import 'package:rubisco_browser/features/mobile/mobile_platform.dart';
import 'package:rubisco_browser/features/settings/frame_statistics_setting.dart';
import 'package:rubisco_browser/features/windows/window_controls.dart';
import 'package:rubisco_browser/features/windows/window_scope.dart';
import 'package:ladybird/ladybird.dart';

class BrowserWindowScreen extends ConsumerStatefulWidget {
  final int viewId;
  const BrowserWindowScreen({super.key, required this.viewId});

  @override
  ConsumerState<BrowserWindowScreen> createState() =>
      _BrowserWindowScreenState();
}

class _BrowserWindowScreenState extends ConsumerState<BrowserWindowScreen>
    with WindowShortcuts, PasskeyPrompts {
  static const Duration _kLayoutTransitionDuration = Duration(
    milliseconds: 240,
  );
  static const Duration _kFullscreenHintDuration = Duration(seconds: 3);

  bool _showFullscreenHint = false;
  Timer? _fullscreenHintTimer;
  late int _windowId;

  @override
  int get shortcutWindowId => _windowId;

  @override
  int get shortcutViewId => widget.viewId;

  @override
  int get passkeyViewId => widget.viewId;

  @override
  void initState() {
    super.initState();

    // Every tab's view texture is created fresh here (each tab is its own
    // route), so a switched-to tab starts with a texture that has nothing to
    // paint: hand libbird this tab's last presented frame to cover that, from
    // the same snapshots the swipe-back stack is built from.
    LadybirdView.lastFrameProvider = HistoryBitmapCache.instance.cloneLastFrame;
    // The desktop interface has its own theme; the phone's is Material's.
    LadybirdView.interfaceBrightnessProvider = (context) =>
        BirdTheme.maybeOf(context)?.brightness ?? Theme.of(context).brightness;
    // Read as the first screen appears, so that a view knows from the start.
    // Not while widgets are being built, when providers cannot be made.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) ref.read(frameStatisticsProvider);
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _windowId = BrowserWindowScope.of(context);
  }

  @override
  void dispose() {
    _fullscreenHintTimer?.cancel();
    super.dispose();
  }

  // A platform-level exit gesture (tapping the overlay button, an Android
  // back gesture) rather than the page exiting on its own. Restores our own
  // chrome/window immediately rather than waiting on the page to confirm —
  // see BrowserFullscreenModeController.exitFromUi for why.
  void _requestExitFullscreen() {
    ref
        .read(browserFullscreenModeControllerProvider(_windowId).notifier)
        .exitFromUi();
  }

  void _showFullscreenHintBriefly() {
    _fullscreenHintTimer?.cancel();
    setState(() => _showFullscreenHint = true);
    _fullscreenHintTimer = Timer(_kFullscreenHintDuration, () {
      if (!mounted) return;
      setState(() => _showFullscreenHint = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final viewId = widget.viewId;
    final layoutMode = ref.watch(browserTabLayoutModeControllerProvider);
    final isVerticalLayout = layoutMode == BrowserTabLayoutMode.vertical;
    final currentTabController = ref.watch(browserTabProvider(viewId));
    final windowId = BrowserWindowScope.of(context);
    final isFullscreen = ref.watch(
      browserFullscreenModeControllerProvider(windowId),
    );

    ref.listen<bool>(browserFullscreenModeControllerProvider(windowId), (
      previous,
      next,
    ) {
      if (next) {
        _showFullscreenHintBriefly();
      } else if (_showFullscreenHint) {
        _fullscreenHintTimer?.cancel();
        setState(() => _showFullscreenHint = false);
      }
    });

    if (currentTabController == null) {
      return const SizedBox.shrink();
    }

    // While fullscreen, a platform back gesture/button should exit
    // fullscreen (like every other browser) instead of doing nothing or
    // navigating away.
    Widget withFullscreenBackHandling(Widget child) {
      return PopScope(
        canPop: !isFullscreen,
        // Also called when something below this blocks the back button, which
        // is then its own business.
        onPopInvokedWithResult: (didPop, result) {
          if (didPop || !isFullscreen) return;
          _requestExitFullscreen();
        },
        child: child,
      );
    }

    if (usesMobileInterface) {
      return withFullscreenBackHandling(
        // Keeps a snapshot of the tab for the tab switcher's cards.
        TabPreviewCapturer(
          controller: currentTabController,
          child: MobileBrowserLayout(viewId: viewId),
        ),
      );
    }

    final padding = MediaQuery.paddingOf(context);
    final showSidebar = isVerticalLayout && !isFullscreen;

    return withFullscreenBackHandling(
      TabPreviewCapturer(
        controller: currentTabController,
        // The phone's layout returned above: from here on it is a desktop.
        child: ColoredBox(
          color: BirdTheme.of(context).frame,
          child: Stack(
            children: [
              Row(
                children: [
                  AnimatedContainer(
                    duration: _kLayoutTransitionDuration,
                    curve: Curves.easeOutCubic,
                    width: showSidebar
                        ? BrowserVerticalTabSidebar.sidebarWidth
                        : 0,
                    child: IgnorePointer(
                      ignoring: !showSidebar,
                      child: ClipRect(
                        child: AnimatedSlide(
                          duration: _kLayoutTransitionDuration,
                          curve: Curves.easeOutCubic,
                          offset: showSidebar
                              ? Offset.zero
                              : const Offset(-0.08, 0),
                          child: AnimatedOpacity(
                            duration: _kLayoutTransitionDuration,
                            curve: Curves.easeOut,
                            opacity: showSidebar ? 1 : 0,
                            child: BrowserVerticalTabSidebar(
                              currentViewId: viewId,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  Expanded(
                    child: isFullscreen
                        ? FindBarLayer(
                            tab: currentTabController,
                            child: BrowserWindow(
                              key: BrowserWindow.keyFor(windowId, viewId),
                              viewId: viewId,
                            ),
                          )
                        // No cross-fade between the two layouts: it faded the
                        // page itself, so switching the tab layout showed the
                        // window behind the content for the duration. The sidebar
                        // still animates; the page is simply always at full
                        // opacity.
                        : (isVerticalLayout
                              ? Column(
                                  key: const ValueKey('vertical-layout'),
                                  children: [
                                    // With the tabs at the side, this bar is
                                    // the top right of the window.
                                    BrowserOmniboxBar(
                                      currentTabController:
                                          currentTabController,
                                      trailing: const WindowControls(),
                                    ),
                                    Expanded(
                                      child: Container(
                                        color: BirdTheme.of(context).toolbar,
                                        child: ClipRRect(
                                          borderRadius: .only(
                                            topLeft: .circular(8),
                                          ),
                                          child: FindBarLayer(
                                            tab: currentTabController,
                                            child: BrowserWindow(
                                              key: BrowserWindow.keyFor(
                                                windowId,
                                                viewId,
                                              ),
                                              viewId: viewId,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                )
                              : Column(
                                  key: const ValueKey('horizontal-layout'),
                                  children: [
                                    SizedBox(height: padding.top),
                                    BrowserTabBar(currentViewId: viewId),
                                    Expanded(
                                      child: FindBarLayer(
                                        tab: currentTabController,
                                        child: BrowserWindow(
                                          key: BrowserWindow.keyFor(
                                            windowId,
                                            viewId,
                                          ),
                                          viewId: viewId,
                                        ),
                                      ),
                                    ),
                                  ],
                                )),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// Shown while the page has a DOM Fullscreen API element active (e.g. a
// fullscreen <video>), giving mouse/touch users a way out beyond Escape.
class _FullscreenExitOverlay extends StatelessWidget {
  final bool showHint;
  final VoidCallback onExit;

  const _FullscreenExitOverlay({required this.showHint, required this.onExit});

  @override
  Widget build(BuildContext context) {
    // Over whatever the page shows, so light on dark in either theme.
    const light = Color(0xFFFFFFFF);
    return Stack(
      children: [
        Positioned(
          top: 12,
          right: 12,
          child: Container(
            decoration: const BoxDecoration(
              color: Color(0x73000000),
              shape: BoxShape.circle,
            ),
            child: BirdToolbarButton(
              glyph: BirdGlyph.fullscreenExit,
              tooltip: 'Exit fullscreen',
              color: light,
              size: 38,
              onPressed: onExit,
            ),
          ),
        ),
        Positioned(
          top: 12,
          left: 0,
          right: 0,
          child: IgnorePointer(
            child: AnimatedOpacity(
              duration: const Duration(milliseconds: 300),
              opacity: showHint ? 1 : 0,
              child: Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xDD000000),
                    borderRadius: BorderRadius.circular(BirdRadius.panel),
                  ),
                  child: Text(
                    'Press Esc to exit fullscreen',
                    style: context.birdText(color: light),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
