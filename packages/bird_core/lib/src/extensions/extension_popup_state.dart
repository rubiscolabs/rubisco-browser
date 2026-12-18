import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ladybird/ladybird.dart';

/// The popup of a toolbar button that is open. The engine makes its view; the
/// app shows it.
class ExtensionPopupState {
  const ExtensionPopupState({
    required this.viewId,
    required this.ownerViewId,
    required this.extensionId,
    required this.width,
    required this.height,
    this.ready = false,
  });

  final int viewId;

  /// The tab it is part of, or -1.
  final int ownerViewId;
  final String extensionId;

  /// Its size in logical pixels, which follows its page.
  final int width;
  final int height;

  /// Whether the page has loaded and shows content, so the popup may show.
  final bool ready;

  ExtensionPopupState copyWith({int? width, int? height, bool? ready}) =>
      ExtensionPopupState(
        viewId: viewId,
        ownerViewId: ownerViewId,
        extensionId: extensionId,
        width: width ?? this.width,
        height: height ?? this.height,
        ready: ready ?? this.ready,
      );
}

/// Follows the engine's popup events. There is one popup at a time, as in
/// Firefox.
class ExtensionPopupNotifier extends Notifier<ExtensionPopupState?> {
  @override
  ExtensionPopupState? build() {
    final subscription = LadybirdExtensions.instance.popups.listen(_onEvent);
    ref.onDispose(() => unawaited(subscription.cancel()));
    return null;
  }

  void _onEvent(ExtensionPopupEvent event) {
    switch (event) {
      case ExtensionPopupOpened():
        state = ExtensionPopupState(
          viewId: event.viewId,
          ownerViewId: event.ownerViewId,
          extensionId: event.extensionId,
          width: event.width,
          height: event.height,
        );
      case ExtensionPopupResized():
        if (state?.viewId == event.viewId) {
          state = state!.copyWith(width: event.width, height: event.height);
        }
      case ExtensionPopupReady():
        if (state?.viewId == event.viewId) {
          state = state!.copyWith(ready: true);
        }
      case ExtensionPopupClosed():
        if (state?.viewId == event.viewId) state = null;
    }
  }

  /// The user closed the popup or clicked away from it.
  void dismiss() {
    final popup = state;
    if (popup == null) return;
    state = null;
    LadybirdExtensions.instance.popupDismissed(popup.viewId);
  }
}

final extensionPopupProvider =
    NotifierProvider<ExtensionPopupNotifier, ExtensionPopupState?>(
      ExtensionPopupNotifier.new,
    );
