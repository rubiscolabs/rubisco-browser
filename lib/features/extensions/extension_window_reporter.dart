import 'dart:async';

import 'package:bird_core/bird_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ladybird/ladybird.dart';
import 'package:rubisco_browser/features/windows/browser_shell.dart';
import 'package:rubisco_browser/features/windows/window_system.dart';

/// Tells the engine's extensions which windows and tabs there are, and does
/// what they ask of them.
///
/// The extensions run in the engine, and know the views that are tabs. The
/// session says which window each tab is in, in what order, and which shows,
/// so this reports it whenever it changes. There is one of these for the app,
/// however many windows it has.
class ExtensionWindowReporter {
  ExtensionWindowReporter(this._ref) {
    _ref.listen<BrowserSession>(
      browserSessionProvider,
      (_, _) => _report(_ref.read(browserSessionProvider)),
      fireImmediately: true,
    );
    _requests = LadybirdExtensions.instance.windowRequests.listen(_handle);
    _ref.onDispose(() => unawaited(_requests.cancel()));
  }

  final Ref _ref;
  late final StreamSubscription<ExtensionWindowRequest> _requests;
  final Set<int> _reported = {};

  BrowserShell get _shell => _ref.read(browserShellProvider);
  WindowSystem get _system => _ref.read(windowSystemProvider);

  void _report(BrowserSession session) {
    final extensions = LadybirdExtensions.instance;
    final focused = session.lastFocused()?.id;
    final present = <int>{};

    for (final window in session.windows) {
      if (window.tabIds.isEmpty) continue;
      present.add(window.id);
      final frame = _system.frameOf(window.id);
      final placed = _system.knowsWindowPositions;
      final active = window.activeTabId;
      extensions.reportWindow(
        windowKey: window.id,
        viewIds: window.tabIds,
        current: active == null ? null : window.tabIds.indexOf(active),
        isPopup: window.isPopup,
        focused: window.id == focused,
        state: _system.isFullscreen(window.id) ? 'fullscreen' : 'normal',
        left: placed ? frame?.left.round() ?? 0 : 0,
        top: placed ? frame?.top.round() ?? 0 : 0,
        width: frame?.width.round() ?? 1280,
        height: frame?.height.round() ?? 800,
      );
    }
    for (final id in _reported.difference(present)) {
      extensions.reportWindow(
        windowKey: id,
        viewIds: const [],
        current: null,
        closing: true,
      );
    }
    _reported
      ..clear()
      ..addAll(present);
  }

  void _handle(ExtensionWindowRequest request) {
    final extensions = LadybirdExtensions.instance;
    try {
      switch (request.kind) {
        case 'activateTab':
          final id = request.viewId;
          if (id == null || _shell.controllerFor(id) == null) {
            return extensions.answerWindowRequest(
              request.id,
              error: 'No tab with that id',
            );
          }
          _shell.showTab(id);
          extensions.answerWindowRequest(request.id);
        case 'openWindow':
          final url = request.urls.isEmpty ? null : request.urls.first;
          final key = request.isPopup
              ? _shell.openPopupWindow(
                  url: url,
                  width: request.width,
                  height: request.height,
                )
              : _shell.openWindow(url: url);
          extensions.answerWindowRequest(request.id, windowKey: key);
        case 'changeWindow':
          if (request.focused ?? false) {
            final session = _ref.read(browserSessionProvider);
            _ref
                .read(browserSessionProvider.notifier)
                .commit(session.focusWindow(request.windowKey));
            _system.raise(request.windowKey);
          }
          extensions.answerWindowRequest(request.id);
        case 'removeWindow':
          if (_shell.supportsMultipleWindows) {
            _shell.closeWindow(request.windowKey);
            extensions.answerWindowRequest(request.id);
          } else {
            extensions.answerWindowRequest(
              request.id,
              error: 'This window cannot be closed',
            );
          }
        default:
          extensions.answerWindowRequest(
            request.id,
            error: 'The browser does not do that yet',
          );
      }
    } on Object catch (error) {
      extensions.answerWindowRequest(request.id, error: '$error');
    }
  }
}

final extensionWindowReporterProvider = Provider<ExtensionWindowReporter>(
  ExtensionWindowReporter.new,
);
