import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:ladybird/ladybird.dart';

/// Shows what the engine's extensions ask of the user, over [child]: whether
/// to install one, whether to give it more, and how an install went. Whatever
/// shows them is the caller's, so desktop and mobile look as they should.
class ExtensionPromptHost extends StatefulWidget {
  const ExtensionPromptHost({
    required this.child,
    required this.showInstall,
    required this.showPermission,
    required this.showNotice,
    this.isActive,
    super.key,
  });

  final Widget child;
  final Future<bool> Function(BuildContext, ExtensionInstallPrompt) showInstall;
  final Future<bool> Function(BuildContext, ExtensionPermissionPrompt)
  showPermission;
  final Future<void> Function(BuildContext, String title, String text)
  showNotice;

  /// Whether this is the place to ask, where the app has several: every window
  /// hears the engine, and one is to answer. Always, if not given.
  final bool Function(BuildContext)? isActive;

  @override
  State<ExtensionPromptHost> createState() => _ExtensionPromptHostState();
}

class _ExtensionPromptHostState extends State<ExtensionPromptHost> {
  final List<StreamSubscription<Object?>> _subscriptions = [];

  @override
  void initState() {
    super.initState();
    final engine = LadybirdExtensions.instance;
    _subscriptions
      ..add(engine.installPrompts.listen(_install))
      ..add(engine.permissionPrompts.listen(_permission))
      ..add(engine.notices.listen(_notice));
  }

  bool get _active => mounted && (widget.isActive?.call(context) ?? true);

  Future<void> _install(ExtensionInstallPrompt prompt) async {
    if (!_active) return;
    final accepted = await widget.showInstall(context, prompt);
    LadybirdExtensions.instance.answerInstall(
      prompt.requestId,
      accepted: accepted,
    );
  }

  Future<void> _permission(ExtensionPermissionPrompt prompt) async {
    if (!_active) return;
    final accepted = await widget.showPermission(context, prompt);
    LadybirdExtensions.instance.answerPermissionPrompt(
      prompt.requestId,
      accepted: accepted,
    );
  }

  Future<void> _notice(({String title, String text}) notice) async {
    if (!_active) return;
    await widget.showNotice(context, notice.title, notice.text);
  }

  @override
  void dispose() {
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
