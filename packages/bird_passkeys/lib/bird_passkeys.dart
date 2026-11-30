/// Passkeys for websites through the platform's credential service, for an app
/// that is a web browser. Requests and responses are the JSON of the WebAuthn
/// specification (`PublicKeyCredentialCreationOptionsJSON` and the rest).
library;

import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Why there is no passkey. [domError] is the name of the `DOMException` the
/// page is to be given.
class PasskeyException implements Exception {
  const PasskeyException(this.domError, [this.message]);

  final String domError;
  final String? message;

  @override
  String toString() => 'PasskeyException($domError): ${message ?? ''}';
}

abstract final class BirdPasskeys {
  static const MethodChannel _channel = MethodChannel('bird_passkeys');

  /// Whether the platform can make and use passkeys for any website the app
  /// shows. That it can is no promise that a given password manager will: see
  /// the package's README.
  static Future<bool> isAvailable() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      return false;
    }
    return await _channel.invokeMethod<bool>('isAvailable') ?? false;
  }

  /// Creates a passkey for the website at [origin] and answers the
  /// `RegistrationResponseJSON`. [clientDataJson] is the client data the
  /// browser made, whose hash the passkey signs.
  static Future<String> create({
    required String origin,
    required Uint8List clientDataJson,
    required String requestJson,
  }) => _ask('create', origin, clientDataJson, requestJson);

  /// Signs in to the website at [origin] with a passkey and answers the
  /// `AuthenticationResponseJSON`.
  static Future<String> get({
    required String origin,
    required Uint8List clientDataJson,
    required String requestJson,
  }) => _ask('get', origin, clientDataJson, requestJson);

  static Future<String> _ask(
    String method,
    String origin,
    Uint8List clientDataJson,
    String requestJson,
  ) async {
    try {
      final response = await _channel.invokeMethod<String>(method, {
        'origin': origin,
        'clientDataJson': clientDataJson,
        'requestJson': requestJson,
      });
      if (response == null) {
        throw const PasskeyException('NotAllowedError');
      }
      return response;
    } on PlatformException catch (error) {
      throw PasskeyException(error.code, error.message);
    }
  }
}
