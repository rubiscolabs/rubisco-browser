import 'package:bird_passkeys/bird_passkeys.dart';
import 'package:flutter/foundation.dart';
import 'package:ladybird/ladybird.dart';

/// Hands the engine the platform's passkey service, where there is one for a
/// browser. Call it once the engine is up.
Future<void> usePlatformPasskeys() async {
  try {
    if (!await BirdPasskeys.isAvailable()) return;
  } on Object catch (error) {
    debugPrint('Passkeys are not available: $error');
    return;
  }
  LadybirdPasskeys.instance.useService((request) async {
    final ask = request.creating ? BirdPasskeys.create : BirdPasskeys.get;
    try {
      return await ask(
        origin: request.origin,
        clientDataJson: request.clientDataJson,
        requestJson: request.requestJson,
      );
    } on PasskeyException catch (error) {
      debugPrint('No passkey: $error');
      throw LadybirdPasskeyFailure(error.domError);
    }
  });
}
