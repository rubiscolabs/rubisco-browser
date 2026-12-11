import 'dart:async';

import 'package:bird_core/bird_core.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ladybird/ladybird.dart';
import 'package:rubisco_browser/features/browser/shortcuts/browser_shortcuts.dart';
import 'package:rubisco_browser/features/browser/shortcuts/run_browser_shortcut.dart';
import 'package:rubisco_browser/features/devtools/browser_devtools.dart';
import 'package:rubisco_browser/features/mobile/mobile_platform.dart';
import 'package:rubisco_browser/features/router/controller.dart';
import 'package:rubisco_browser/features/windows/window_system.dart';

/// The browser's shortcuts, for a screen that fills a window with a page.
///
/// A shortcut happens at once if the keyboard is anywhere but in the page, or
/// if it is one a page never hears of. Otherwise the page is given the key, and
/// the shortcut happens if the engine hands the key back.
mixin WindowShortcuts<T extends ConsumerStatefulWidget> on ConsumerState<T> {
  /// The window this screen fills.
  int get shortcutWindowId;

  /// The tab it shows.
  int get shortcutViewId;

  StreamSubscription<UnhandledPageKey>? _pageKeys;

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onHardwareKey);
    _pageKeys = LadybirdController.unhandledKeys.listen(_onKeyThePageLeft);
    LadybirdView.isReservedKey = (event) =>
        browserShortcutFor(event.logicalKey)?.command.isReserved ?? false;
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onHardwareKey);
    unawaited(_pageKeys?.cancel());
    super.dispose();
  }

  bool _pageHasKeyboard() {
    final tab = ref.read(browserTabProvider(shortcutViewId));
    // A page that crashed hands nothing back.
    if (tab == null || tab.crashNotifier.value != null) return false;
    final focused = FocusManager.instance.primaryFocus?.context
        ?.findAncestorWidgetOfExactType<LadybirdView>();
    return identical(focused?.controller, tab);
  }

  // Searching, with the keyboard in the developer tools, is theirs.
  bool _isForDevTools(BrowserShortcut shortcut) =>
      devToolsHasFocus(ref, shortcutViewId) &&
      switch (shortcut.command) {
        BrowserCommand.find ||
        BrowserCommand.findNext ||
        BrowserCommand.findPrevious => true,
        _ => false,
      };

  bool _onHardwareKey(KeyEvent event) {
    if (event is KeyUpEvent) return false;
    if (event.logicalKey == LogicalKeyboardKey.browserBack) {
      return _onBackKey(event);
    }
    // Before the others: some of these need no Command or Control.
    if (handleDevToolsShortcut(
      ref,
      event,
      windowId: shortcutWindowId,
      tabId: shortcutViewId,
    )) {
      return true;
    }
    final shortcut = browserShortcutFor(event.logicalKey);
    if (shortcut == null) return false;
    if (event is KeyRepeatEvent && !shortcut.command.repeats) return false;
    if (_isForDevTools(shortcut)) return false;
    if (!shortcut.command.isReserved && _pageHasKeyboard()) return false;
    // Keyboard handlers hear every window's keys, so each acts only on its own.
    if (!ref
        .read(windowSystemProvider)
        .claimShortcut(shortcutWindowId, event)) {
      return false;
    }
    return _run(shortcut);
  }

  // A keyboard's Back key (XF86Back), which is also what a Linux phone's back
  // gesture sends. It is never the page's: the engine has no key code for it.
  bool _onBackKey(KeyEvent event) {
    if (event is KeyRepeatEvent) return true;
    if (!ref
        .read(windowSystemProvider)
        .claimShortcut(shortcutWindowId, event)) {
      return false;
    }
    if (usesMobileInterface) {
      // What Android's back button does: put away what is over the page (a
      // sheet, a menu, the address editor), else go back through the tab's
      // history, else close a tab a page opened. The mobile screens' PopScopes
      // decide which. Only leaving the app is left out, which on Android sends
      // it to the background, and here would quit it.
      unawaited(routerController.routerDelegate.popRoute());
      return true;
    }
    return _run(
      const BrowserShortcut(
        LogicalKeyboardKey.browserBack,
        BrowserCommand.goBack,
      ),
    );
  }

  void _onKeyThePageLeft(UnhandledPageKey key) {
    if (!mounted || key.viewId != shortcutViewId) return;
    final shortcut = browserShortcutForPageKey(key);
    // A reserved one has happened already.
    if (shortcut == null || shortcut.command.isReserved) return;
    if (key.repeat && !shortcut.command.repeats) return;
    _run(shortcut);
  }

  bool _run(BrowserShortcut shortcut) => runBrowserShortcut(
    shortcut,
    ref: ref,
    context: context,
    windowId: shortcutWindowId,
    viewId: shortcutViewId,
  );
}
