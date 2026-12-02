import 'package:bird_core/bird_core.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:rubisco_browser/features/bookmarks/bookmark_actions.dart';
import 'package:rubisco_browser/features/bookmarks/bookmark_edit_requests.dart';
import 'package:rubisco_browser/features/browser/shortcuts/browser_shortcuts.dart';
import 'package:rubisco_browser/features/browser/state/address_focus.dart';
import 'package:rubisco_browser/features/browser/state/find_in_page.dart';
import 'package:rubisco_browser/features/browser/state/omnibox_state.dart';
import 'package:rubisco_browser/features/browser/state/tab_actions.dart';
import 'package:rubisco_browser/features/browser/state/tab_layout_mode.dart';
import 'package:rubisco_browser/features/mobile/mobile_platform.dart';
import 'package:rubisco_browser/features/mobile/settings/mobile_settings_page.dart';
import 'package:rubisco_browser/features/mobile/widgets/mobile_overlays.dart';
import 'package:rubisco_browser/features/windows/browser_shell.dart';
import 'package:rubisco_browser/features/windows/window_system.dart';

/// Does what [shortcut] asks in window [windowId], which is showing the tab
/// [viewId]. Says whether there was anything to do.
bool runBrowserShortcut(
  BrowserShortcut shortcut, {
  required WidgetRef ref,
  required BuildContext context,
  required int windowId,
  required int viewId,
}) {
  final shell = ref.read(browserShellProvider);
  final windows = ref.read(windowSystemProvider);
  final tab = ref.read(browserTabProvider(viewId));
  if (tab == null) return false;

  final window = shell.session.window(windowId);
  // A popup is one page: it has no tabs to open or go between, and no address
  // bar.
  final isPopup = window?.isPopup ?? false;

  bool showTabAt(int Function(int current, int count) index) {
    final tabs = window?.tabIds ?? const <int>[];
    if (isPopup || tabs.isEmpty) return false;
    final next = index(tabs.indexOf(viewId), tabs.length);
    if (next < 0 || next >= tabs.length) return false;
    if (tabs[next] != viewId) shell.showTab(tabs[next]);
    return true;
  }

  switch (shortcut.command) {
    case BrowserCommand.newWindow:
      if (!windows.supportsMultipleWindows) return false;
      shell.openWindow();
    case BrowserCommand.closeWindow:
      if (!windows.supportsMultipleWindows) return false;
      shell.closeWindow(windowId);
    case BrowserCommand.newTab:
      BrowserTabActions.openNewTab(ref, context);
    case BrowserCommand.reopenClosedTab:
      return BrowserTabActions.reopenClosedTab(ref, context);
    case BrowserCommand.closeTab:
      if (isPopup) {
        shell.closeWindow(windowId);
      } else {
        BrowserTabActions.closeTab(
          context,
          currentViewId: viewId,
          closeViewId: viewId,
        );
      }
    case BrowserCommand.nextTab:
      return showTabAt((current, count) => (current + 1) % count);
    case BrowserCommand.previousTab:
      return showTabAt((current, count) => (current - 1 + count) % count);
    case BrowserCommand.showTab:
      return showTabAt((_, _) => shortcut.tab);
    case BrowserCommand.showLastTab:
      return showTabAt((_, count) => count - 1);
    case BrowserCommand.reload:
      tab.reload();
    case BrowserCommand.goBack:
      tab.goBack();
    case BrowserCommand.goForward:
      tab.goForward();
    case BrowserCommand.focusAddress:
      if (isPopup) return false;
      AddressFocusRequests.instance.request(viewId);
    case BrowserCommand.find:
      FindInPage.instance.open(viewId);
    case BrowserCommand.findNext:
      FindInPage.instance.step(viewId, forwards: true);
    case BrowserCommand.findPrevious:
      FindInPage.instance.step(viewId, forwards: false);
    case BrowserCommand.zoomIn:
      tab.stepPageZoom(1);
    case BrowserCommand.zoomOut:
      tab.stepPageZoom(-1);
    case BrowserCommand.resetZoom:
      tab.stepPageZoom(0);
    case BrowserCommand.bookmarkPage:
      if (isPopup || tab.isOnNewTabPage || tab.isOnBookmarksPage) {
        return false;
      }
      final omnibox = ref.read(browserOmniboxProvider.notifier);
      if (usesMobileInterface) {
        omnibox.toggleBookmarkForCurrentView(tab);
      } else if (!BookmarkEditRequests.instance.request(viewId)) {
        // Nowhere to show it, as in fullscreen: only make sure it is kept.
        omnibox.refreshBookmarks(tab);
        if (omnibox.bookmarkFor(tab) == null) omnibox.addBookmarkForView(tab);
      }
    case BrowserCommand.manageBookmarks:
      if (isPopup || usesMobileInterface) return false;
      if (!tab.isOnBookmarksPage) {
        if (tab.isOnNewTabPage) {
          tab.navigate(kBookmarksUrl);
        } else {
          BrowserTabActions.openUrlInNewTab(ref, context, kBookmarksUrl);
        }
      }
    case BrowserCommand.openSettings:
      if (usesMobileInterface) {
        pushMobilePage<void>(context, const MobileSettingsPage());
      } else {
        BrowserTabActions.openUrlInNewTab(ref, context, 'about:settings');
      }
    case BrowserCommand.viewSource:
      tab.viewSource();
    case BrowserCommand.toggleTabLayout:
      if (isPopup || usesMobileInterface) return false;
      ref.read(browserTabLayoutModeControllerProvider.notifier).toggle();
  }
  return true;
}
