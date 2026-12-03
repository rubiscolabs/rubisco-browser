import 'dart:async';

import 'package:bird_ui/bird_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ladybird/ladybird.dart';
import 'package:rubisco_browser/features/mobile/mobile_platform.dart';
import 'package:rubisco_browser/features/mobile/widgets/mobile_overlays.dart';
import 'package:rubisco_browser/features/page_prompts/html_date.dart';
import 'package:rubisco_browser/features/page_prompts/prompt_files.dart';
import 'package:rubisco_browser/features/page_prompts/prompt_pickers.dart';
import 'package:rubisco_browser/features/page_prompts/prompt_widgets.dart';

/// What a page typed into a dialog, where nothing typed is the dialog's
/// cancelling.
class _Typed {
  const _Typed(this.text);
  final String? text;
}

/// Shows what the page on screen asks of the user: the dialogs of `alert()`,
/// `confirm()` and `prompt()`, leaving the page, the picker of files, a colour
/// or a date, the options of a `<select>`, and what a form says is wrong.
///
/// A question belongs to the tab it was asked in, so it is shown by the screen
/// that shows the tab, and goes away from it, unanswered, when the tab does.
/// The tab's page waits for it until a screen shows the tab again.
mixin PagePromptHost<T extends ConsumerStatefulWidget> on ConsumerState<T> {
  /// The tab whose page this screen shows.
  LadybirdController? get promptController;

  /// What the page is drawn in, which says where on the screen it is.
  RenderBox? get promptPageBox;

  int? _promptView;

  // The dialogs that are up, by the question they are for.
  final Map<int, Route<dynamic>> _promptRoutes = {};
  final Set<int> _promptsShown = {};
  // Questions whose dialog went away with the tab rather than being answered.
  final Set<int> _promptsTakenDown = {};

  OverlayEntry? _validationBubble;
  Timer? _validationTimer;

  /// Shows what [viewId] asks, from now on. Call it whenever the tab changes.
  void followPagePrompts(int? viewId) {
    if (_promptView == viewId) return;
    stopPagePrompts();
    _promptView = viewId;
    if (viewId == null) return;
    // Called as the screen is built, and what the tab asked before is shown
    // at once, which a screen being built cannot have routes pushed for.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _promptView == viewId) {
        LadybirdPagePrompts.instance.present(viewId, _onPagePrompt);
      }
    });
  }

  /// Stops showing what the tab asks, and takes down what is up.
  void stopPagePrompts() {
    final view = _promptView;
    if (view != null) {
      LadybirdPagePrompts.instance.stopPresenting(view, _onPagePrompt);
    }
    _promptView = null;
    _takeDownPagePrompts();
    _hideValidation();
  }

  void _takeDownPagePrompt(int id) {
    final route = _promptRoutes.remove(id);
    if (route == null) return;
    _promptsTakenDown.add(id);
    if (route.isActive) route.navigator?.removeRoute(route);
  }

  void _takeDownPagePrompts() {
    for (final entry in _promptRoutes.entries.toList()) {
      _promptsTakenDown.add(entry.key);
      final route = entry.value;
      if (route.isActive) route.navigator?.removeRoute(route);
    }
    _promptRoutes.clear();
  }

  void _onPagePrompt(LadybirdPagePrompt prompt) {
    if (!mounted) return;
    switch (prompt.kind) {
      case 'dismiss':
        _takeDownPagePrompts();
        _hideValidation();
      case 'validation':
        _showValidation(prompt);
      case 'withdraw':
        _takeDownPagePrompt((prompt.data['prompt'] as num).toInt());
      default:
        unawaited(_answer(prompt));
    }
  }

  Future<void> _answer(LadybirdPagePrompt prompt) async {
    final id = prompt.id;
    // A screen that is shown the question again while it is still up does not
    // ask it twice.
    if (!_promptsShown.add(id)) return;
    Map<String, Object?>? answer;
    try {
      answer = await _ask(prompt);
    } on Object catch (error) {
      debugPrint('A page prompt could not be shown: $error');
      answer = _walkedAway(prompt.kind);
    }
    _promptsShown.remove(id);
    _promptRoutes.remove(id);
    if (_promptsTakenDown.remove(id) || answer == null) return;
    LadybirdPagePrompts.instance.answer(id, answer);
  }

  // What a user who walked away from the question has said.
  Map<String, Object?> _walkedAway(String kind) => switch (kind) {
    'confirm' || 'paste' => {'accepted': false},
    'beforeunload' => {'accepted': true},
    'prompt' => {'value': null},
    'file' => {'paths': <String>[]},
    'select' => {'id': null},
    'color' => {'color': null, 'done': true},
    'date' => {'value': null},
    _ => <String, Object?>{},
  };

  String get _site {
    final host =
        Uri.tryParse(promptController?.urlNotifier.value ?? '')?.host ?? '';
    return host.isEmpty ? 'This page says' : '$host says';
  }

  Future<R?> _dialog<R>(
    int id, {
    required String title,
    String? message,
    Widget? content,
    required List<PromptAction<R>> actions,
  }) {
    return showPromptDialog<R>(
      context,
      title: title,
      message: message,
      content: content,
      actions: actions,
      onRoute: (route) => _promptRoutes[id] = route,
    );
  }

  /// Null where the dialog was taken down, for the question to be asked again.
  Future<Map<String, Object?>?> _ask(LadybirdPagePrompt prompt) async {
    final data = prompt.data;
    final id = prompt.id;
    switch (prompt.kind) {
      case 'alert':
        final heard = await _dialog<bool>(
          id,
          title: _site,
          message: data['message'] as String? ?? '',
          actions: [
            PromptAction('OK', () => true, primary: true, isDefault: true),
          ],
        );
        return heard == null ? null : <String, Object?>{};

      case 'confirm':
        final accepted = await _dialog<bool>(
          id,
          title: _site,
          message: data['message'] as String? ?? '',
          actions: [
            PromptAction('Cancel', () => false),
            PromptAction('OK', () => true, primary: true, isDefault: true),
          ],
        );
        return accepted == null ? null : {'accepted': accepted};

      case 'paste':
        final host =
            Uri.tryParse(promptController?.urlNotifier.value ?? '')?.host ?? '';
        final allowed = await _dialog<bool>(
          id,
          title: 'Allow paste?',
          message:
              '${host.isEmpty ? 'This page' : host} wants to see what you '
              'copied.',
          actions: [
            PromptAction('Cancel', () => false),
            PromptAction('Paste', () => true, primary: true),
          ],
        );
        return allowed == null ? null : {'accepted': allowed};

      case 'beforeunload':
        final leave = await _dialog<bool>(
          id,
          title: 'Leave site?',
          message: 'Changes you made may not be saved.',
          actions: [
            PromptAction('Stay', () => false),
            PromptAction('Leave', () => true, primary: true),
          ],
        );
        return leave == null ? null : {'accepted': leave};

      case 'prompt':
        final text = TextEditingController(
          text: data['default'] as String? ?? '',
        );
        try {
          final typed = await _dialog<_Typed>(
            id,
            title: _site,
            message: data['message'] as String? ?? '',
            content: Builder(
              builder: (context) => PromptTextField(
                controller: text,
                autofocus: true,
                onSubmitted: (value) =>
                    Navigator.of(context).pop(_Typed(value)),
              ),
            ),
            actions: [
              PromptAction('Cancel', () => const _Typed(null)),
              PromptAction('OK', () => _Typed(text.text), primary: true),
            ],
          );
          return typed == null ? null : {'value': typed.text};
        } finally {
          text.dispose();
        }

      case 'file':
        final paths = await pickPromptFiles(
          accept: [
            for (final entry in data['accept'] as List? ?? const []) '$entry',
          ],
          multiple: data['multiple'] as bool? ?? false,
        );
        return {'paths': paths};

      case 'select':
        return _askSelect(prompt);

      case 'color':
        return _askColor(prompt);

      case 'date':
        return _askDate(prompt);
    }
    return <String, Object?>{};
  }

  Future<Map<String, Object?>?> _askSelect(LadybirdPagePrompt prompt) async {
    final data = prompt.data;
    final entries = SelectEntry.allFrom(data['items'] as List? ?? const []);
    final box = promptPageBox;
    final density = MediaQuery.devicePixelRatioOf(context);
    final at = box == null || !box.attached
        ? Offset.zero
        : box.localToGlobal(
            Offset(
              ((data['x'] as num?) ?? 0) / density,
              ((data['y'] as num?) ?? 0) / density,
            ),
          );

    int? chosen;
    if (usesMobileInterface) {
      chosen = await showMobileSheet<int>(
        context: context,
        builder: (sheet) {
          final route = ModalRoute.of(sheet);
          if (route != null) _promptRoutes[prompt.id] = route;
          return SelectOptionList(
            entries: entries,
            onChosen: (id) => Navigator.of(sheet).pop(id),
          );
        },
      );
    } else {
      await showBirdMenu(context, at, [
        for (final entry in entries)
          BirdMenuItem(
            entry.label,
            enabled: !entry.disabled,
            checked: entry.isHeading ? null : entry.selected,
            onSelected: entry.id == null ? null : () => chosen = entry.id,
          ),
      ]);
    }
    if (_promptsTakenDown.contains(prompt.id)) return null;
    return {'id': chosen};
  }

  Future<Map<String, Object?>?> _askColor(LadybirdPagePrompt prompt) async {
    final initial = prompt.data['color'] as String? ?? '#000000';
    final color = ValueNotifier<String>(initial);
    // The page follows the colour as it is picked.
    void follow() => LadybirdPagePrompts.instance.answer(prompt.id, {
      'color': color.value,
      'done': false,
    });
    color.addListener(follow);
    try {
      final picked = await _dialog<_Typed>(
        prompt.id,
        title: 'Pick a colour',
        content: ColorPickerContent(color: color),
        actions: [
          PromptAction('Cancel', () => const _Typed(null)),
          PromptAction(
            'OK',
            () => _Typed(color.value),
            primary: true,
            isDefault: true,
          ),
        ],
      );
      color.removeListener(follow);
      if (picked == null) return null;
      if (picked.text == null) {
        // Cancelled: the page goes back to what it had.
        LadybirdPagePrompts.instance.answer(prompt.id, {
          'color': initial,
          'done': false,
        });
      }
      return {'color': picked.text, 'done': true};
    } finally {
      color.dispose();
    }
  }

  Future<Map<String, Object?>?> _askDate(LadybirdPagePrompt prompt) async {
    final data = prompt.data;
    final kind = HtmlDateKind.of(data['inputType'] as String? ?? '');
    if (kind == null) return {'value': null};
    final picked = ValueNotifier<DateTime?>(
      parseHtmlDate(kind, data['value'] as String? ?? ''),
    );
    try {
      final result = await _dialog<_Typed>(
        prompt.id,
        title: switch (kind) {
          HtmlDateKind.date => 'Pick a date',
          HtmlDateKind.month => 'Pick a month',
          HtmlDateKind.week => 'Pick a week',
          HtmlDateKind.time => 'Pick a time',
          HtmlDateKind.datetimeLocal => 'Pick a date and time',
        },
        content: DatePickerContent(
          kind: kind,
          picked: picked,
          minimum: parseHtmlDate(kind, data['min'] as String? ?? ''),
          maximum: parseHtmlDate(kind, data['max'] as String? ?? ''),
        ),
        actions: [
          PromptAction('Cancel', () => const _Typed(null)),
          PromptAction('Clear', () => const _Typed('')),
          PromptAction(
            'OK',
            () => _Typed(
              picked.value == null ? null : formatHtmlDate(kind, picked.value!),
            ),
            primary: true,
            isDefault: true,
          ),
        ],
      );
      return result == null ? null : {'value': result.text};
    } finally {
      picked.dispose();
    }
  }

  void _showValidation(LadybirdPagePrompt prompt) {
    _hideValidation();
    final message = prompt.data['message'] as String? ?? '';
    if (message.isEmpty) return;
    final box = promptPageBox;
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (box == null || !box.attached || overlay == null) return;
    final density = MediaQuery.devicePixelRatioOf(context);
    final at = box.localToGlobal(
      Offset(
        ((prompt.data['x'] as num?) ?? 0) / density,
        ((prompt.data['y'] as num?) ?? 0) / density,
      ),
    );
    final entry = OverlayEntry(
      builder: (context) => Positioned(
        left: at.dx,
        top: at.dy + 6,
        child: IgnorePointer(child: _ValidationBubble(message)),
      ),
    );
    overlay.insert(entry);
    _validationBubble = entry;
    _validationTimer = Timer(const Duration(seconds: 4), _hideValidation);
  }

  void _hideValidation() {
    _validationTimer?.cancel();
    _validationTimer = null;
    _validationBubble?.remove();
    _validationBubble?.dispose();
    _validationBubble = null;
  }
}

class _ValidationBubble extends StatelessWidget {
  const _ValidationBubble(this.message);

  final String message;

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 280),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: const Color(0xEB202124),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: Text(
            message,
            style: const TextStyle(
              inherit: false,
              fontSize: 13,
              height: 1.3,
              color: Color(0xFFFFFFFF),
              decoration: TextDecoration.none,
            ),
          ),
        ),
      ),
    );
  }
}
