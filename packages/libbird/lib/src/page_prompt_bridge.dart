import 'dart:convert';
import 'dart:ffi' as ffi;

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:ladybird/src/engine_library.dart';

typedef _PromptNative =
    ffi.Void Function(ffi.Uint64, ffi.Int, ffi.Pointer<ffi.Char>);

/// Something a page asks of the user outside of its own contents, or shows
/// them: see `PagePromptCallback` in the engine's C interface for the kinds and
/// what each is answered with.
class LadybirdPagePrompt {
  const LadybirdPagePrompt(this.id, this.viewId, this.data);

  final int id;
  final int viewId;
  final Map<String, Object?> data;

  String get kind => data['kind'] as String? ?? '';

  /// Whether the page waits for an answer to it.
  bool get asksQuestion =>
      !const {'validation', 'dismiss', 'withdraw'}.contains(kind);
}

/// How what pages ask of the user reaches the app: the dialogs of `alert()`,
/// `confirm()` and `prompt()`, leaving a page, choosing files, a colour or a
/// date, the options of a `<select>`, and what a form says is wrong.
///
/// A page waits for its question to be answered, and in a tab that is not on
/// screen it waits until the tab is. So a question stays here, unanswered, until
/// a screen shows the tab it is about, and is put to each screen that shows it
/// until one answers.
class LadybirdPagePrompts {
  LadybirdPagePrompts._();

  static final LadybirdPagePrompts instance = LadybirdPagePrompts._();

  late final ffi.DynamicLibrary _library = openEngineLibrary();

  ffi.NativeCallable<_PromptNative>? _callable;

  // Who shows each view's questions.
  final Map<int, void Function(LadybirdPagePrompt prompt)> _presenters = {};

  // What a view asked and has not been answered, oldest first.
  final Map<int, List<LadybirdPagePrompt>> _unanswered = {};

  /// Shows what view [viewId] asks with [present], from now on. What it asked
  /// before and was not answered is put to it at once.
  void present(int viewId, void Function(LadybirdPagePrompt prompt) present) {
    _presenters[viewId] = present;
    if (!_install()) return;
    for (final prompt in List.of(_unanswered[viewId] ?? const [])) {
      present(prompt);
    }
  }

  /// Stops showing what view [viewId] asks with [present]. What is unanswered
  /// stays so, for the next screen that shows the view.
  void stopPresenting(
    int viewId,
    void Function(LadybirdPagePrompt prompt) present,
  ) {
    if (_presenters[viewId] == present) _presenters.remove(viewId);
  }

  /// Answers question [id] of the engine: see the kinds in its C interface. An
  /// answer with `"done": false`, as a colour picker gives while the user moves
  /// about in it, leaves the question open.
  void answer(int id, Map<String, Object?> answer) {
    if (answer['done'] != false) {
      for (final list in _unanswered.values) {
        list.removeWhere((prompt) => prompt.id == id);
      }
    }
    final json = jsonEncode(answer).toNativeUtf8();
    try {
      _library.lookupFunction<
        ffi.Void Function(ffi.Uint64, ffi.Pointer<ffi.Char>),
        void Function(int, ffi.Pointer<ffi.Char>)
      >('respond_page_prompt')(id, json.cast());
    } finally {
      malloc.free(json);
    }
  }

  bool _install() {
    if (_callable != null) return true;
    final callable = ffi.NativeCallable<_PromptNative>.listener(_onPrompt);
    try {
      _library.lookupFunction<
        ffi.Void Function(ffi.Pointer<ffi.NativeFunction<_PromptNative>>),
        void Function(ffi.Pointer<ffi.NativeFunction<_PromptNative>>)
      >('set_page_prompt_callback')(callable.nativeFunction);
    } on ArgumentError catch (error) {
      callable.close();
      debugPrint('This engine cannot ask what pages ask of the user: $error');
      return false;
    }
    _callable = callable;
    return true;
  }

  void _onPrompt(int id, int viewId, ffi.Pointer<ffi.Char> json) {
    final text = json.cast<Utf8>().toDartString();
    malloc.free(json);
    final prompt = LadybirdPagePrompt(
      id,
      viewId,
      jsonDecode(text) as Map<String, Object?>,
    );
    if (prompt.kind == 'withdraw') {
      _unanswered[viewId]?.removeWhere(
        (asked) => asked.id == prompt.data['prompt'],
      );
    } else if (prompt.kind == 'dismiss') {
      // The view is gone, and its questions with it.
      _unanswered.remove(viewId);
    } else if (prompt.asksQuestion) {
      (_unanswered[viewId] ??= []).add(prompt);
    }
    _presenters[viewId]?.call(prompt);
  }
}
