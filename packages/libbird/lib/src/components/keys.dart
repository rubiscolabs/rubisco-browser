import 'package:flutter/services.dart';

// The engine's names for keys: `Web::UIEvents::KeyCode`, in
// LibWebCommon/UIEvents/KeyCode.h. A key that is not here reaches a page with
// no code, so it can neither be told apart nor have its default action.
final Map<LogicalKeyboardKey, int> _keyCodes = {
  LogicalKeyboardKey.backspace: 0x08,
  LogicalKeyboardKey.tab: 0x09,
  LogicalKeyboardKey.enter: 0x0D,
  LogicalKeyboardKey.numpadEnter: 0x0D,
  LogicalKeyboardKey.shiftLeft: 0x10,
  LogicalKeyboardKey.shiftRight: 0xB0,
  LogicalKeyboardKey.controlLeft: 0x11,
  LogicalKeyboardKey.controlRight: 0xB1,
  LogicalKeyboardKey.altLeft: 0x12,
  LogicalKeyboardKey.altRight: 0xB2,
  LogicalKeyboardKey.altGraph: 0xE1,
  LogicalKeyboardKey.pause: 0x13,
  LogicalKeyboardKey.capsLock: 0x14,
  LogicalKeyboardKey.escape: 0x1B,
  LogicalKeyboardKey.space: 0x20,
  LogicalKeyboardKey.pageUp: 0x21,
  LogicalKeyboardKey.pageDown: 0x22,
  LogicalKeyboardKey.end: 0x23,
  LogicalKeyboardKey.home: 0x24,
  LogicalKeyboardKey.arrowLeft: 0x25,
  LogicalKeyboardKey.arrowUp: 0x26,
  LogicalKeyboardKey.arrowRight: 0x27,
  LogicalKeyboardKey.arrowDown: 0x28,
  LogicalKeyboardKey.printScreen: 0x2A,
  LogicalKeyboardKey.delete: 0x2E,
  LogicalKeyboardKey.parenthesisRight: 0x60,
  LogicalKeyboardKey.exclamation: 0x61,
  LogicalKeyboardKey.at: 0x62,
  LogicalKeyboardKey.numberSign: 0x63,
  LogicalKeyboardKey.dollar: 0x64,
  LogicalKeyboardKey.percent: 0x65,
  LogicalKeyboardKey.caret: 0x66,
  LogicalKeyboardKey.ampersand: 0x67,
  LogicalKeyboardKey.asterisk: 0x68,
  LogicalKeyboardKey.numpadMultiply: 0x68,
  LogicalKeyboardKey.parenthesisLeft: 0x69,
  LogicalKeyboardKey.add: 0x6A,
  LogicalKeyboardKey.numpadAdd: 0x6A,
  LogicalKeyboardKey.minus: 0x6B,
  LogicalKeyboardKey.numpadSubtract: 0x6B,
  LogicalKeyboardKey.slash: 0x6C,
  LogicalKeyboardKey.numpadDivide: 0x6C,
  LogicalKeyboardKey.comma: 0x6D,
  LogicalKeyboardKey.period: 0x6E,
  LogicalKeyboardKey.numpadDecimal: 0x6E,
  LogicalKeyboardKey.colon: 0x6F,
  LogicalKeyboardKey.f1: 0x70,
  LogicalKeyboardKey.f2: 0x71,
  LogicalKeyboardKey.f3: 0x72,
  LogicalKeyboardKey.f4: 0x73,
  LogicalKeyboardKey.f5: 0x74,
  LogicalKeyboardKey.f6: 0x75,
  LogicalKeyboardKey.f7: 0x76,
  LogicalKeyboardKey.f8: 0x77,
  LogicalKeyboardKey.f9: 0x78,
  LogicalKeyboardKey.f10: 0x79,
  LogicalKeyboardKey.f11: 0x7A,
  LogicalKeyboardKey.f12: 0x7B,
  LogicalKeyboardKey.quote: 0x7C,
  LogicalKeyboardKey.quoteSingle: 0x7D,
  LogicalKeyboardKey.insert: 0x7E,
  LogicalKeyboardKey.semicolon: 0x7F,
  LogicalKeyboardKey.less: 0x80,
  LogicalKeyboardKey.equal: 0x81,
  LogicalKeyboardKey.numpadEqual: 0x81,
  LogicalKeyboardKey.greater: 0x82,
  LogicalKeyboardKey.question: 0x83,
  LogicalKeyboardKey.bracketLeft: 0x84,
  LogicalKeyboardKey.bracketRight: 0x85,
  LogicalKeyboardKey.backslash: 0x86,
  LogicalKeyboardKey.underscore: 0x87,
  LogicalKeyboardKey.braceLeft: 0x88,
  LogicalKeyboardKey.braceRight: 0x89,
  LogicalKeyboardKey.bar: 0x8A,
  LogicalKeyboardKey.tilde: 0x8B,
  LogicalKeyboardKey.backquote: 0x8C,
  LogicalKeyboardKey.numLock: 0x90,
  LogicalKeyboardKey.scrollLock: 0x91,
  LogicalKeyboardKey.metaLeft: 0x92,
  LogicalKeyboardKey.metaRight: 0xAC,
  LogicalKeyboardKey.contextMenu: 0xAB,
  LogicalKeyboardKey.numpad0: 0x30,
  LogicalKeyboardKey.numpad1: 0x31,
  LogicalKeyboardKey.numpad2: 0x32,
  LogicalKeyboardKey.numpad3: 0x33,
  LogicalKeyboardKey.numpad4: 0x34,
  LogicalKeyboardKey.numpad5: 0x35,
  LogicalKeyboardKey.numpad6: 0x36,
  LogicalKeyboardKey.numpad7: 0x37,
  LogicalKeyboardKey.numpad8: 0x38,
  LogicalKeyboardKey.numpad9: 0x39,
};

int getLadybirdKeyCode(LogicalKeyboardKey key) {
  // Letters and digits are their ASCII codes.
  if (key.keyId >= LogicalKeyboardKey.keyA.keyId &&
      key.keyId <= LogicalKeyboardKey.keyZ.keyId) {
    return key.keyId - LogicalKeyboardKey.keyA.keyId + 0x41;
  }
  if (key.keyId >= LogicalKeyboardKey.digit0.keyId &&
      key.keyId <= LogicalKeyboardKey.digit9.keyId) {
    return key.keyId - LogicalKeyboardKey.digit0.keyId + 0x30;
  }
  return _keyCodes[key] ?? 0; // Invalid
}

int getModifiersForEvent(Set<LogicalKeyboardKey> pressedKeys) {
  int modifiers = 0;
  for (final key in pressedKeys) {
    if (key == LogicalKeyboardKey.altLeft || key == LogicalKeyboardKey.altRight) {
      modifiers |= (1 << 0); // Mod_Alt
    }
    if (key == LogicalKeyboardKey.controlLeft || key == LogicalKeyboardKey.controlRight) {
      modifiers |= (1 << 1); // Mod_Ctrl
    }
    if (key == LogicalKeyboardKey.shiftLeft || key == LogicalKeyboardKey.shiftRight) {
      modifiers |= (1 << 2); // Mod_Shift
    }
    if (key == LogicalKeyboardKey.metaLeft || key == LogicalKeyboardKey.metaRight) {
      modifiers |= (1 << 3); // Mod_Super
    }
  }
  return modifiers;
}
