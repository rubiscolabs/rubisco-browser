import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:ladybird/src/controller.dart';

/// Offers a page's forms to Android's autofill service, which is where a
/// password manager comes in, and fills in what it chooses. Elsewhere there is
/// nothing to do.
class LadybirdAutofill {
  LadybirdAutofill._() {
    if (_supported) _channel.setMethodCallHandler(_onCall);
  }

  static final LadybirdAutofill instance = LadybirdAutofill._();

  static bool get _supported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  static const MethodChannel _channel = MethodChannel('ladybird/autofill');

  // The view whose form the system was last told of.
  LadybirdController? _owner;
  String? _sent;

  // What each password field held when first seen, and whether one has been
  // given something since: what makes leaving the page worth a save.
  final Map<int, String> _passwordsAtFirst = {};
  bool _passwordEntered = false;

  /// Tells of the form [controller]'s page has the focus in, if it has one:
  /// [fieldJson] is what the engine says of the focused field, and [viewOrigin]
  /// where the page is drawn, in physical pixels of the Flutter view.
  void show(
    LadybirdController controller,
    String fieldJson,
    Offset viewOrigin,
  ) {
    if (!_supported) return;
    final form = _formOf(fieldJson, viewOrigin);
    if (form == null) {
      hide(controller);
      return;
    }
    if (!identical(_owner, controller)) {
      finish(save: false);
      _owner = controller;
    }
    for (final field in form['fields']! as List<Map<String, Object?>>) {
      if (field['type'] != 'password') continue;
      final value = field['value']! as String;
      final first = _passwordsAtFirst.putIfAbsent(
        field['id']! as int,
        () => value,
      );
      if (value.isNotEmpty && value != first) _passwordEntered = true;
    }
    final encoded = jsonEncode(form);
    if (encoded == _sent) return;
    _sent = encoded;
    _invoke('focus', form);
  }

  /// The keyboard left [controller]'s page.
  void hide(LadybirdController controller) {
    if (!_supported || !identical(_owner, controller) || _sent == null) return;
    _sent = null;
    _invoke('blur');
  }

  /// [controller]'s page was left, as by sending its form.
  void pageLeft(LadybirdController controller) {
    if (identical(_owner, controller)) finish(save: _passwordEntered);
  }

  void finish({required bool save}) {
    if (!_supported || _owner == null) return;
    _owner = null;
    _sent = null;
    _passwordsAtFirst.clear();
    _passwordEntered = false;
    _invoke('finish', {'save': save});
  }

  void _invoke(String method, [Object? arguments]) {
    _channel.invokeMethod<void>(method, arguments).catchError((Object error) {
      debugPrint('Autofill is unavailable: $error');
    });
  }

  static Map<String, Object?>? _formOf(String fieldJson, Offset viewOrigin) {
    if (fieldJson.isEmpty) return null;
    final Object? decoded;
    try {
      decoded = jsonDecode(fieldJson);
    } on FormatException {
      return null;
    }
    if (decoded is! Map) return null;
    final origin = decoded['origin'];
    final form = decoded['form'];
    final focused = decoded['id'];
    if (origin is! String || form is! List || focused is! int) return null;
    // Logins belong to a site, which a page with no web address is not.
    if (!origin.startsWith('https://') && !origin.startsWith('http://')) {
      return null;
    }

    final fields = <Map<String, Object?>>[];
    for (final field in form) {
      if (field is! Map || field['id'] is! int) continue;
      final rect = field['rect'];
      if (rect is! List || rect.length != 4) continue;
      fields.add({
        'id': field['id'],
        for (final key in const [
          'type',
          'name',
          'htmlId',
          'autocomplete',
          'placeholder',
          'label',
          'value',
        ])
          key: field[key] ?? '',
        'left': (viewOrigin.dx + (rect[0] as num)).round(),
        'top': (viewOrigin.dy + (rect[1] as num)).round(),
        'width': (rect[2] as num).round(),
        'height': (rect[3] as num).round(),
      });
    }
    // A form is worth telling of only where there is a login to speak of.
    if (!fields.any(_isCredential)) return null;
    return {'origin': origin, 'focused': focused, 'fields': fields};
  }

  static bool _isCredential(Map<String, Object?> field) {
    final type = field['type'];
    final autocomplete = (field['autocomplete'] as String).toLowerCase();
    final names = '${field['name']} ${field['htmlId']}'.toLowerCase();
    return type == 'password' ||
        type == 'email' ||
        autocomplete.contains('username') ||
        autocomplete.contains('password') ||
        autocomplete.contains('one-time-code') ||
        autocomplete.startsWith('cc-') ||
        names.contains('user') ||
        names.contains('login') ||
        names.contains('email');
  }

  Future<void> _onCall(MethodCall call) async {
    if (call.method != 'fill') return;
    final chosen = call.arguments;
    if (chosen is! Map) return;
    _owner?.autofillFields({
      for (final MapEntry(:key, :value) in chosen.entries)
        if (key is int && value is String) key: value,
    });
  }
}
