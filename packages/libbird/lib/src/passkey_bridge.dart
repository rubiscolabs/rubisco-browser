import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';

typedef _PromptNative =
    ffi.Void Function(ffi.Uint64, ffi.Int, ffi.Pointer<ffi.Char>);
typedef _RequestNative =
    ffi.Void Function(ffi.Uint64, ffi.Pointer<ffi.Char>, ffi.Pointer<ffi.Char>);

/// Something a page's passkey ceremony asks of the user, or tells them: see
/// `PasskeyPromptCallback` in the engine's C interface for the kinds.
class LadybirdPasskeyPrompt {
  const LadybirdPasskeyPrompt(this.id, this.viewId, this.data);

  final int id;
  final int viewId;
  final Map<String, Object?> data;

  String get kind => data['kind'] as String? ?? '';
}

/// A passkey the platform's own service is to make or use.
class LadybirdPasskeyRequest {
  const LadybirdPasskeyRequest({
    required this.creating,
    required this.origin,
    required this.clientDataJson,
    required this.requestJson,
  });

  final bool creating;

  /// The website asking, which the browser vouches for.
  final String origin;

  /// The client data the engine made, whose hash the passkey signs.
  final Uint8List clientDataJson;

  /// The WebAuthn JSON of the options.
  final String requestJson;
}

/// Why the platform gave no passkey: the name of the `DOMException` the page
/// gets.
class LadybirdPasskeyFailure implements Exception {
  const LadybirdPasskeyFailure(this.domError);
  final String domError;
}

/// Answers a [LadybirdPasskeyRequest] with the WebAuthn JSON of the
/// credential, or throws a [LadybirdPasskeyFailure].
typedef LadybirdPasskeyService =
    Future<String> Function(LadybirdPasskeyRequest request);

/// How pages' passkey ceremonies reach the app. The engine has passkeys of its
/// own, security keys and phones, whose prompts the app shows; or the app hands
/// the engine the platform's service, which then asks the user itself.
class LadybirdPasskeys {
  LadybirdPasskeys._();

  static final LadybirdPasskeys instance = LadybirdPasskeys._();

  late final ffi.DynamicLibrary _library = Platform.isAndroid
      ? ffi.DynamicLibrary.open('libengine.so')
      : ffi.DynamicLibrary.process();

  ffi.NativeCallable<_PromptNative>? _prompts;
  ffi.NativeCallable<_RequestNative>? _requests;
  LadybirdPasskeyService? _service;

  // Who shows each view's prompts.
  final Map<int, void Function(LadybirdPasskeyPrompt prompt)> _presenters = {};

  /// Shows the prompts of view [viewId] with [present] from now on.
  void present(
    int viewId,
    void Function(LadybirdPasskeyPrompt prompt) present,
  ) {
    _presenters[viewId] = present;
    if (_prompts != null) return;
    final callable = ffi.NativeCallable<_PromptNative>.listener(_onPrompt);
    try {
      _library.lookupFunction<
        ffi.Void Function(ffi.Pointer<ffi.NativeFunction<_PromptNative>>),
        void Function(ffi.Pointer<ffi.NativeFunction<_PromptNative>>)
      >('set_passkey_prompt_callback')(callable.nativeFunction);
    } on ArgumentError catch (error) {
      callable.close();
      debugPrint('This engine cannot prompt for passkeys: $error');
      return;
    }
    _prompts = callable;
  }

  /// Stops showing view [viewId]'s prompts with [present].
  void stopPresenting(
    int viewId,
    void Function(LadybirdPasskeyPrompt prompt) present,
  ) {
    if (_presenters[viewId] == present) _presenters.remove(viewId);
  }

  /// Sends every passkey request to [service], the platform's own.
  void useService(LadybirdPasskeyService service) {
    _service = service;
    if (_requests != null) return;
    final callable = ffi.NativeCallable<_RequestNative>.listener(_onRequest);
    try {
      _library.lookupFunction<
        ffi.Void Function(ffi.Pointer<ffi.NativeFunction<_RequestNative>>),
        void Function(ffi.Pointer<ffi.NativeFunction<_RequestNative>>)
      >('set_passkey_request_callback')(callable.nativeFunction);
    } on ArgumentError catch (error) {
      callable.close();
      debugPrint('This engine takes no passkey service: $error');
      return;
    }
    _requests = callable;
  }

  /// Answers a "choice" prompt with the index chosen, or null for none.
  void answerChoice(int id, int? choice) => _answer(id, {'choice': choice});

  /// Answers a "pin" prompt, with null where the user gave none.
  void answerPin(int id, String? pin) => _answer(id, {'pin': pin});

  /// The user gave up on a "securityKey" prompt.
  void cancelSecurityKey(int id) => _answer(id, {'cancel': true});

  void _answer(int id, Map<String, Object?> answer) {
    final json = jsonEncode(answer).toNativeUtf8();
    _library.lookupFunction<
      ffi.Void Function(ffi.Uint64, ffi.Pointer<ffi.Char>),
      void Function(int, ffi.Pointer<ffi.Char>)
    >('respond_passkey_prompt')(id, json.cast());
    malloc.free(json);
  }

  void _onPrompt(int id, int viewId, ffi.Pointer<ffi.Char> json) {
    final text = json.cast<Utf8>().toDartString();
    malloc.free(json);
    final data = jsonDecode(text) as Map<String, Object?>;
    final prompt = LadybirdPasskeyPrompt(id, viewId, data);
    final presenter = _presenters[viewId];
    if (presenter != null) {
      presenter(prompt);
      return;
    }
    // No screen shows the view: a question is answered with nothing, so that
    // the page is not left waiting.
    switch (prompt.kind) {
      case 'choice':
        answerChoice(id, null);
      case 'pin':
        answerPin(id, null);
      case 'securityKey':
        cancelSecurityKey(id);
    }
  }

  Future<void> _onRequest(
    int id,
    ffi.Pointer<ffi.Char> typePointer,
    ffi.Pointer<ffi.Char> requestPointer,
  ) async {
    final type = typePointer.cast<Utf8>().toDartString();
    final json = requestPointer.cast<Utf8>().toDartString();
    malloc
      ..free(typePointer)
      ..free(requestPointer);

    String? response;
    var failure = 'NotAllowedError';
    try {
      final request = jsonDecode(json) as Map<String, Object?>;
      response = await _service!(
        LadybirdPasskeyRequest(
          creating: type == 'create',
          origin: request['origin']! as String,
          clientDataJson: base64Url.decode(
            base64Url.normalize(request['clientDataJson']! as String),
          ),
          requestJson: jsonEncode(request['request']),
        ),
      );
    } on LadybirdPasskeyFailure catch (error) {
      failure = error.domError;
    } on Object catch (error) {
      debugPrint('The passkey service failed: $error');
    }
    _respond(id, response, failure);
  }

  void _respond(int id, String? response, String failure) {
    final responsePointer = response?.toNativeUtf8();
    final failurePointer = failure.toNativeUtf8();
    _library.lookupFunction<
      ffi.Void Function(
        ffi.Uint64,
        ffi.Pointer<ffi.Char>,
        ffi.Pointer<ffi.Char>,
      ),
      void Function(int, ffi.Pointer<ffi.Char>, ffi.Pointer<ffi.Char>)
    >('respond_passkey_request')(
      id,
      responsePointer?.cast<ffi.Char>() ?? ffi.nullptr,
      failurePointer.cast(),
    );
    if (responsePointer != null) malloc.free(responsePointer);
    malloc.free(failurePointer);
  }
}
