import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:bird_ui/bird_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ladybird/ladybird.dart';

/// Shows what the engine's own passkeys, security keys and phones ask, over the
/// window showing the page that wants one. Where the platform's service makes
/// passkeys, as on Android, none of these come: it asks for itself.
mixin PasskeyPrompts<T extends ConsumerStatefulWidget> on ConsumerState<T> {
  /// The tab whose prompts this screen shows.
  int get passkeyViewId;

  int? _presentedView;

  // The dialog that is up, to take down when the engine says so.
  Route<void>? _dialog;
  final ValueNotifier<String?> _phoneState = ValueNotifier(null);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _followView();
  }

  @override
  void didUpdateWidget(T oldWidget) {
    super.didUpdateWidget(oldWidget);
    _followView();
  }

  void _followView() {
    if (_presentedView == passkeyViewId) return;
    final previous = _presentedView;
    if (previous != null) {
      LadybirdPasskeys.instance.stopPresenting(previous, _onPrompt);
    }
    _presentedView = passkeyViewId;
    LadybirdPasskeys.instance.present(passkeyViewId, _onPrompt);
  }

  @override
  void dispose() {
    final view = _presentedView;
    if (view != null) {
      LadybirdPasskeys.instance.stopPresenting(view, _onPrompt);
    }
    _phoneState.dispose();
    super.dispose();
  }

  void _onPrompt(LadybirdPasskeyPrompt prompt) {
    if (!mounted) return;
    final data = prompt.data;
    final site = data['rpId'] as String? ?? 'this website';
    switch (prompt.kind) {
      case 'dismiss':
        _takeDown();
      case 'phone':
        _phoneState.value = data['state'] as String?;
      case 'choice':
        _showChoice(prompt, site);
      case 'securityKey':
        _showSecurityKey(prompt, site);
      case 'pin':
        _showPin(prompt, site);
      case 'message':
        unawaited(
          showBirdAlert(
            context,
            title: 'Passkey',
            message: _messageText(data['message'] as String? ?? '', site),
          ),
        );
    }
  }

  void _takeDown() {
    final dialog = _dialog;
    _dialog = null;
    if (dialog != null && dialog.isActive) {
      dialog.navigator?.removeRoute(dialog);
    }
  }

  // Shows a dialog that [_takeDown] can reach. [onClosed] is called if the user
  // closes it without answering.
  void _show(
    Widget Function(BuildContext context, VoidCallback answered) builder, {
    required VoidCallback onClosed,
  }) {
    _takeDown();
    var answered = false;
    Route<void>? route;
    unawaited(
      showBirdDialog<void>(
        context: context,
        builder: (context) {
          route ??= ModalRoute.of(context) as Route<void>?;
          _dialog = route;
          return builder(context, () {
            answered = true;
            _dialog = null;
            Navigator.of(context).pop();
          });
        },
      ).then((_) {
        // Taken down by the engine, the question has no answer to give.
        final byEngine = route != null && _dialog != route;
        if (!answered && !byEngine) onClosed();
        if (_dialog == route) _dialog = null;
      }),
    );
  }

  void _showChoice(LadybirdPasskeyPrompt prompt, String site) {
    final passkeys = LadybirdPasskeys.instance;
    final kind = prompt.data['choice'] as String? ?? '';
    final options = [
      for (final option in prompt.data['options'] as List? ?? const [])
        '$option',
    ];
    final title = switch (kind) {
      'authenticator' => 'Where should the passkey for $site go?',
      'otherWaysToSignIn' => 'Try another way to sign in to $site',
      'otherWaysToCreate' => 'Try another way to create a passkey for $site',
      'passkeysNotRead' => 'Your passkeys could not be read',
      _ =>
        options.isEmpty
            ? 'No passkey for $site'
            : 'Sign in to $site with a passkey',
    };
    _show(
      onClosed: () => passkeys.answerChoice(prompt.id, null),
      (context, answered) => BirdDialog(
        title: title,
        content: options.isEmpty
            ? null
            : Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final (index, option) in options.indexed)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: BirdButton(
                        option,
                        onPressed: () {
                          passkeys.answerChoice(prompt.id, index);
                          answered();
                        },
                      ),
                    ),
                ],
              ),
        actions: [
          BirdDialogAction(
            options.isEmpty ? 'OK' : 'Cancel',
            onPressed: () {
              passkeys.answerChoice(prompt.id, null);
              answered();
            },
          ),
        ],
      ),
    );
  }

  void _showSecurityKey(LadybirdPasskeyPrompt prompt, String site) {
    final passkeys = LadybirdPasskeys.instance;
    final creating = prompt.data['creating'] == true;
    final encoded = prompt.data['qrCode'] as String?;
    final modules = encoded == null
        ? null
        : base64Url.decode(base64Url.normalize(encoded));
    _phoneState.value = null;
    _show(
      onClosed: () => passkeys.cancelSecurityKey(prompt.id),
      (context, answered) => BirdDialog(
        title: creating
            ? 'Create a passkey for $site'
            : 'Sign in to $site with a passkey',
        message: modules == null
            ? 'Insert your security key and touch it.'
            : 'Touch your security key, or scan this code with your phone.',
        content: modules == null
            ? null
            : Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _QrCode(modules),
                  ValueListenableBuilder<String?>(
                    valueListenable: _phoneState,
                    builder: (context, state, _) => Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(
                        _phoneText(state),
                        textAlign: TextAlign.center,
                        style: context.birdText(
                          color: context.bird.textSecondary,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
        actions: [
          BirdDialogAction(
            'Cancel',
            onPressed: () {
              passkeys.cancelSecurityKey(prompt.id);
              answered();
            },
          ),
        ],
      ),
    );
  }

  void _showPin(LadybirdPasskeyPrompt prompt, String site) {
    _takeDown();
    final reason = prompt.data['reason'] as String? ?? '';
    unawaited(
      showBirdPrompt(
        context,
        title: switch (reason) {
          'securityKeyWrong' => 'Wrong security key PIN, try again',
          'newBrowserPin' => 'Choose a PIN for your passkeys',
          'browserPinRequired' => 'Enter your passkey PIN',
          'browserPinWrong' => 'Wrong passkey PIN, try again',
          _ => 'Enter your security key PIN',
        },
        message: 'For $site.',
        obscureText: true,
        confirmLabel: 'Continue',
      ).then(
        (pin) => LadybirdPasskeys.instance.answerPin(
          prompt.id,
          pin == null || pin.isEmpty ? null : pin,
        ),
      ),
    );
  }

  static String _phoneText(String? state) => switch (state) {
    'bluetoothIsOff' => 'Turn on Bluetooth to use your phone.',
    'bluetoothIsNotAllowed' =>
      'Allow Rubisco to use Bluetooth to use your phone.',
    'noBluetooth' => 'This computer has no Bluetooth, so a phone cannot help.',
    'connecting' => 'Connecting to your phone…',
    'waitingForUser' => 'Continue on your phone.',
    _ => '',
  };

  static String _messageText(String message, String site) => switch (message) {
    'securityKeyHasNoPasskey' => 'This security key has no passkey for $site.',
    'securityKeyAlreadyHasPasskey' =>
      'This security key already has a passkey for $site.',
    'securityKeyPinBlocked' => 'This security key’s PIN is blocked.',
    'securityKeyNotSupported' => 'This security key cannot be used here.',
    'phoneHasNoPasskey' => 'Your phone has no passkey for $site.',
    'phoneAlreadyHasPasskey' => 'Your phone already has a passkey for $site.',
    _ => 'Your phone cannot be used here.',
  };
}

/// A QR code from the engine's modules, one byte each, row by row.
class _QrCode extends StatelessWidget {
  const _QrCode(this.modules);

  final Uint8List modules;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: 220,
    child: CustomPaint(painter: _QrPainter(modules)),
  );
}

class _QrPainter extends CustomPainter {
  const _QrPainter(this.modules);

  final Uint8List modules;

  // The blank border a scanner needs around a code, in modules.
  static const int _quiet = 4;

  @override
  void paint(Canvas canvas, Size size) {
    final side = math.sqrt(modules.length).round();
    if (side == 0 || side * side != modules.length) return;
    final module = size.width / (side + 2 * _quiet);
    // Dark on light in either theme, which is what scanners read.
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = const Color(0xFFFFFFFF),
    );
    final dark = Paint()
      ..color = const Color(0xFF000000)
      ..isAntiAlias = false;
    for (var y = 0; y < side; y++) {
      for (var x = 0; x < side; x++) {
        if (modules[y * side + x] == 0) continue;
        canvas.drawRect(
          Rect.fromLTWH(
            (x + _quiet) * module,
            (y + _quiet) * module,
            module + 0.5,
            module + 0.5,
          ),
          dark,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_QrPainter oldDelegate) =>
      !identical(oldDelegate.modules, modules);
}
