import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:ladybird/ladybird.dart';

/// What a keyboard shortcut asks the browser to do.
enum BrowserCommand {
  newWindow,
  closeWindow,
  newTab,
  reopenClosedTab,
  closeTab,
  nextTab,
  previousTab,

  /// Shows the tab at [BrowserShortcut.tab], counting from 0.
  showTab,
  showLastTab,
  reload,
  goBack,
  goForward,
  focusAddress,
  find,
  findNext,
  findPrevious,
  zoomIn,
  zoomOut,
  resetZoom,
  bookmarkPage,
  manageBookmarks,
  openSettings,
  viewSource,
  toggleTabLayout;

  /// Whether a page never hears of this one's keys. Chrome keeps the same few
  /// to itself, so that no page can stop a tab or a window being opened, closed
  /// or left. Every other shortcut is the page's first: it happens only if the
  /// page does nothing with the key.
  bool get isReserved => switch (this) {
    newWindow ||
    closeWindow ||
    newTab ||
    reopenClosedTab ||
    closeTab ||
    nextTab ||
    previousTab => true,
    _ => false,
  };

  /// Whether holding the keys down does it again and again.
  bool get repeats => switch (this) {
    zoomIn || zoomOut || findNext || findPrevious => true,
    _ => false,
  };
}

/// The keys held together with one that makes a shortcut.
typedef ShortcutModifiers = ({bool control, bool alt, bool shift, bool meta});

class BrowserShortcut {
  const BrowserShortcut(
    this.key,
    this.command, {
    this.control = false,
    this.alt = false,
    this.shift = false,
    this.meta = false,
    this.tab = 0,
  });

  final LogicalKeyboardKey key;
  final BrowserCommand command;
  final bool control;
  final bool alt;
  final bool shift;
  final bool meta;
  final int tab;

  bool _matches(ShortcutModifiers held) =>
      held.control == control &&
      held.alt == alt &&
      held.shift == shift &&
      held.meta == meta;
}

/// The browser's shortcuts, as each platform's browsers have them.
///
/// Going back and forward with Command or Alt and an arrow is not here: the
/// engine does that itself, once the page has left the key alone.
List<BrowserShortcut> _shortcutsFor(TargetPlatform platform) {
  final apple =
      platform == TargetPlatform.macOS || platform == TargetPlatform.iOS;

  // With the platform's main shortcut key: Command, or Control.
  BrowserShortcut primary(
    LogicalKeyboardKey key,
    BrowserCommand command, {
    bool shift = false,
    bool alt = false,
    int tab = 0,
  }) => BrowserShortcut(
    key,
    command,
    meta: apple,
    control: !apple,
    shift: shift,
    alt: alt,
    tab: tab,
  );

  const digits = [
    LogicalKeyboardKey.digit1,
    LogicalKeyboardKey.digit2,
    LogicalKeyboardKey.digit3,
    LogicalKeyboardKey.digit4,
    LogicalKeyboardKey.digit5,
    LogicalKeyboardKey.digit6,
    LogicalKeyboardKey.digit7,
    LogicalKeyboardKey.digit8,
  ];

  return [
    primary(LogicalKeyboardKey.keyN, BrowserCommand.newWindow),
    primary(LogicalKeyboardKey.keyW, BrowserCommand.closeWindow, shift: true),
    primary(LogicalKeyboardKey.keyT, BrowserCommand.newTab),
    primary(
      LogicalKeyboardKey.keyT,
      BrowserCommand.reopenClosedTab,
      shift: true,
    ),
    primary(LogicalKeyboardKey.keyW, BrowserCommand.closeTab),

    const BrowserShortcut(
      LogicalKeyboardKey.tab,
      BrowserCommand.nextTab,
      control: true,
    ),
    const BrowserShortcut(
      LogicalKeyboardKey.tab,
      BrowserCommand.previousTab,
      control: true,
      shift: true,
    ),
    if (apple) ...[
      // Shift turns the brackets into braces on some layouts.
      for (final key in [
        LogicalKeyboardKey.bracketRight,
        LogicalKeyboardKey.braceRight,
      ])
        primary(key, BrowserCommand.nextTab, shift: true),
      for (final key in [
        LogicalKeyboardKey.bracketLeft,
        LogicalKeyboardKey.braceLeft,
      ])
        primary(key, BrowserCommand.previousTab, shift: true),
      primary(LogicalKeyboardKey.arrowRight, BrowserCommand.nextTab, alt: true),
      primary(
        LogicalKeyboardKey.arrowLeft,
        BrowserCommand.previousTab,
        alt: true,
      ),
    ] else ...[
      primary(LogicalKeyboardKey.pageDown, BrowserCommand.nextTab),
      primary(LogicalKeyboardKey.pageUp, BrowserCommand.previousTab),
    ],
    for (final (index, key) in digits.indexed)
      primary(key, BrowserCommand.showTab, tab: index),
    primary(LogicalKeyboardKey.digit9, BrowserCommand.showLastTab),

    primary(LogicalKeyboardKey.keyR, BrowserCommand.reload),
    primary(LogicalKeyboardKey.keyR, BrowserCommand.reload, shift: true),
    const BrowserShortcut(LogicalKeyboardKey.f5, BrowserCommand.reload),

    if (apple) ...[
      primary(LogicalKeyboardKey.bracketLeft, BrowserCommand.goBack),
      primary(LogicalKeyboardKey.bracketRight, BrowserCommand.goForward),
    ],

    primary(LogicalKeyboardKey.keyL, BrowserCommand.focusAddress),
    const BrowserShortcut(LogicalKeyboardKey.f6, BrowserCommand.focusAddress),
    if (!apple)
      const BrowserShortcut(
        LogicalKeyboardKey.keyD,
        BrowserCommand.focusAddress,
        alt: true,
      ),

    primary(LogicalKeyboardKey.keyF, BrowserCommand.find),
    primary(LogicalKeyboardKey.keyG, BrowserCommand.findNext),
    primary(LogicalKeyboardKey.keyG, BrowserCommand.findPrevious, shift: true),
    const BrowserShortcut(LogicalKeyboardKey.f3, BrowserCommand.findNext),
    const BrowserShortcut(
      LogicalKeyboardKey.f3,
      BrowserCommand.findPrevious,
      shift: true,
    ),

    for (final key in [
      LogicalKeyboardKey.equal,
      LogicalKeyboardKey.add,
      LogicalKeyboardKey.numpadAdd,
    ]) ...[
      primary(key, BrowserCommand.zoomIn),
      primary(key, BrowserCommand.zoomIn, shift: true),
    ],
    primary(LogicalKeyboardKey.minus, BrowserCommand.zoomOut),
    primary(LogicalKeyboardKey.numpadSubtract, BrowserCommand.zoomOut),
    primary(LogicalKeyboardKey.digit0, BrowserCommand.resetZoom),
    primary(LogicalKeyboardKey.numpad0, BrowserCommand.resetZoom),

    primary(LogicalKeyboardKey.keyD, BrowserCommand.bookmarkPage),
    // Chrome's keys for it.
    if (apple)
      primary(
        LogicalKeyboardKey.keyB,
        BrowserCommand.manageBookmarks,
        alt: true,
      )
    else
      primary(
        LogicalKeyboardKey.keyO,
        BrowserCommand.manageBookmarks,
        shift: true,
      ),
    primary(LogicalKeyboardKey.comma, BrowserCommand.openSettings),
    primary(LogicalKeyboardKey.keyU, BrowserCommand.viewSource, alt: apple),
    primary(
      LogicalKeyboardKey.keyS,
      BrowserCommand.toggleTabLayout,
      shift: true,
    ),
  ];
}

final Map<TargetPlatform, List<BrowserShortcut>> _shortcuts = {};

List<BrowserShortcut> get _platformShortcuts =>
    _shortcuts[defaultTargetPlatform] ??= _shortcutsFor(defaultTargetPlatform);

/// The shortcut [key] makes with the keys held now.
BrowserShortcut? browserShortcutFor(LogicalKeyboardKey key) {
  final keyboard = HardwareKeyboard.instance;
  final held = (
    control: keyboard.isControlPressed,
    alt: keyboard.isAltPressed,
    shift: keyboard.isShiftPressed,
    meta: keyboard.isMetaPressed,
  );
  for (final shortcut in _platformShortcuts) {
    if (shortcut.key == key && shortcut._matches(held)) return shortcut;
  }
  return null;
}

/// The shortcut that a key a page left alone makes.
BrowserShortcut? browserShortcutForPageKey(UnhandledPageKey unhandled) {
  // The engine's bits: Alt, Control, Shift and Command, from the lowest.
  final held = (
    alt: unhandled.modifiers & 1 != 0,
    control: unhandled.modifiers & 2 != 0,
    shift: unhandled.modifiers & 4 != 0,
    meta: unhandled.modifiers & 8 != 0,
  );
  for (final shortcut in _platformShortcuts) {
    if (shortcut._matches(held) &&
        getLadybirdKeyCode(shortcut.key) == unhandled.keycode) {
      return shortcut;
    }
  }
  return null;
}
