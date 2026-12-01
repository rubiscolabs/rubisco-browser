import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';

typedef _ResultNative =
    ffi.Void Function(ffi.Int, ffi.Uint64, ffi.Pointer<ffi.Char>, ffi.Bool);

/// A row the engine suggests for what was typed in the address bar.
class LadybirdSuggestion {
  const LadybirdSuggestion({
    required this.source,
    required this.text,
    required this.display,
    this.title,
    this.subtitle,
    this.isVerbatim = false,
    this.relevance = 0,
  });

  factory LadybirdSuggestion.fromJson(Map<String, Object?> json) =>
      LadybirdSuggestion(
        source: json['source'] as String? ?? '',
        text: json['text'] as String? ?? '',
        display: json['display'] as String? ?? json['text'] as String? ?? '',
        title: json['title'] as String?,
        subtitle: json['subtitle'] as String?,
        isVerbatim: json['isVerbatim'] as bool? ?? false,
        relevance: (json['relevance'] as num?)?.toInt() ?? 0,
      );

  /// Where it comes from: "search", "remoteUrl", "history", "bookmark",
  /// "adaptive", "literalUrl", "webUi" or "chooseSearchEngine".
  final String source;

  /// What the field takes when it is chosen: an address, or words to search.
  final String text;

  /// What the row shows of it.
  final String display;
  final String? title;
  final String? subtitle;
  final bool isVerbatim;
  final int relevance;

  /// Words a search engine suggests, as against a page.
  bool get isRemote => source == 'search' || source == 'remoteUrl';
}

/// What the engine has made of a query so far.
class LadybirdSuggestionResult {
  const LadybirdSuggestionResult(this.queryId, this.rows, this.isFinal);

  final int queryId;
  final List<LadybirdSuggestion> rows;
  final bool isFinal;
}

/// The engine's omnibox suggestions: the search engine's own, which it asks for
/// where the settings allow it, with those from the history.
class LadybirdSuggestions {
  LadybirdSuggestions._();

  static final LadybirdSuggestions instance = LadybirdSuggestions._();

  late final ffi.DynamicLibrary _library = Platform.isAndroid
      ? ffi.DynamicLibrary.open('libengine.so')
      : ffi.DynamicLibrary.process();

  late final _setCallback = _library
      .lookupFunction<
        ffi.Void Function(ffi.Pointer<ffi.NativeFunction<_ResultNative>>),
        void Function(ffi.Pointer<ffi.NativeFunction<_ResultNative>>)
      >('set_autocomplete_callback');
  late final _query = _library
      .lookupFunction<
        ffi.Void Function(ffi.Int, ffi.Uint64, ffi.Pointer<ffi.Char>, ffi.Int),
        void Function(int, int, ffi.Pointer<ffi.Char>, int)
      >('autocomplete_query');
  late final _cancel = _library
      .lookupFunction<ffi.Void Function(ffi.Int), void Function(int)>(
        'autocomplete_cancel',
      );

  ffi.NativeCallable<_ResultNative>? _callable;
  bool _unavailable = false;
  int _nextQueryId = 1;

  final Map<int, ValueNotifier<LadybirdSuggestionResult?>> _results = {};

  /// What the engine suggested last for the omnibox of view [viewId].
  ValueListenable<LadybirdSuggestionResult?> results(int viewId) =>
      _results.putIfAbsent(viewId, () => ValueNotifier(null));

  /// Asks for the suggestions for [text], which come to [results] as they are
  /// made. Returns the number that tells them from the answers to earlier text,
  /// or null where the engine has none.
  int? query(int viewId, String text, {int limit = 8}) {
    if (!_connect()) return null;
    results(viewId);
    final id = _nextQueryId++;
    final native = text.toNativeUtf8();
    try {
      _query(viewId, id, native.cast(), limit);
    } finally {
      malloc.free(native);
    }
    return id;
  }

  /// Ends the query that is under way for view [viewId].
  void cancel(int viewId) {
    if (_connect()) _cancel(viewId);
  }

  /// Lets go of what is kept for a view that is gone.
  void forget(int viewId) => _results.remove(viewId);

  bool _connect() {
    if (_callable != null) return true;
    if (_unavailable) return false;
    final callable = ffi.NativeCallable<_ResultNative>.listener(_onResult);
    try {
      _setCallback(callable.nativeFunction);
    } on ArgumentError catch (error) {
      callable.close();
      _unavailable = true;
      debugPrint('The engine makes no search suggestions: $error');
      return false;
    }
    _callable = callable;
    return true;
  }

  void _onResult(
    int viewId,
    int queryId,
    ffi.Pointer<ffi.Char> json,
    bool isFinal,
  ) {
    final text = json.cast<Utf8>().toDartString();
    malloc.free(json);
    final notifier = _results[viewId];
    if (notifier == null) return;
    final rows = [
      for (final row in jsonDecode(text) as List)
        LadybirdSuggestion.fromJson((row as Map).cast<String, Object?>()),
    ];
    notifier.value = LadybirdSuggestionResult(queryId, rows, isFinal);
  }
}
