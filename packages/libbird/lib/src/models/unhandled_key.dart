/// A key a page was given and had no use for.
class UnhandledPageKey {
  const UnhandledPageKey({
    required this.viewId,
    required this.keycode,
    required this.modifiers,
    required this.repeat,
  });

  final int viewId;

  /// As [getLadybirdKeyCode] names keys.
  final int keycode;

  /// As [getModifiersForEvent] counts them.
  final int modifiers;

  /// Whether the key is repeating because it is held down.
  final bool repeat;
}
