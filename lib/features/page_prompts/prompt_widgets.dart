import 'package:bird_ui/bird_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:material_ui/material_ui.dart'
    show
        AlertDialog,
        FilledButton,
        InputDecoration,
        TextButton,
        TextField,
        showDialog;
import 'package:rubisco_browser/features/mobile/mobile_platform.dart';
import 'package:rubisco_browser/features/mobile/theme/mobile_theme.dart';

/// The colours of whichever interface the app is showing, for the widgets of
/// what pages ask that are drawn once for both.
class PromptColors {
  const PromptColors({
    required this.accent,
    required this.onAccent,
    required this.text,
    required this.muted,
    required this.line,
  });

  factory PromptColors.of(BuildContext context) {
    if (usesMobileInterface) {
      final colors = context.mobile;
      return PromptColors(
        accent: colors.accent,
        onAccent: colors.onAccent,
        text: colors.text,
        muted: colors.textSecondary,
        line: colors.divider,
      );
    }
    final colors = context.bird;
    return PromptColors(
      accent: colors.accent,
      onAccent: colors.onAccent,
      text: colors.text,
      muted: colors.textSecondary,
      line: colors.separator,
    );
  }

  final Color accent;
  final Color onAccent;
  final Color text;
  final Color muted;
  final Color line;
}

/// A button of a dialog, and what the dialog answers when it is pressed.
class PromptAction<T> {
  const PromptAction(
    this.label,
    this.value, {
    this.primary = false,
    this.isDefault = false,
  });

  final String label;

  /// Asked when the button is pressed, so that it can answer with what was
  /// typed in the dialog by then.
  final T Function() value;

  /// The one that goes ahead.
  final bool primary;

  /// What Return does, on the desktop.
  final bool isDefault;
}

/// A dialog in the style of the interface that is up: the desktop's, or the
/// phone's. [onRoute] is given its route, which taking down the dialog needs.
Future<T?> showPromptDialog<T>(
  BuildContext context, {
  required String title,
  String? message,
  Widget? content,
  required List<PromptAction<T>> actions,
  ValueChanged<Route<dynamic>>? onRoute,
}) {
  if (!usesMobileInterface) {
    return showBirdDialog<T>(
      context: context,
      builder: (context) {
        final route = ModalRoute.of(context);
        if (route != null) onRoute?.call(route);
        return BirdDialog(
          title: title,
          message: message,
          content: content,
          actions: [
            for (final action in actions)
              BirdDialogAction(
                action.label,
                kind: action.primary
                    ? BirdButtonKind.primary
                    : BirdButtonKind.secondary,
                isDefault: action.isDefault,
                onPressed: () => Navigator.of(context).pop(action.value()),
              ),
          ],
        );
      },
    );
  }
  return showDialog<T>(
    context: context,
    barrierDismissible: false,
    builder: (context) {
      final route = ModalRoute.of(context);
      if (route != null) onRoute?.call(route);
      return AlertDialog(
        title: Text(title),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (message != null) Text(message),
            if (message != null && content != null) const SizedBox(height: 12),
            ?content,
          ],
        ),
        actions: [
          for (final action in actions)
            action.primary
                ? FilledButton(
                    onPressed: () => Navigator.of(context).pop(action.value()),
                    child: Text(action.label),
                  )
                : TextButton(
                    onPressed: () => Navigator.of(context).pop(action.value()),
                    child: Text(action.label),
                  ),
        ],
      );
    },
  );
}

/// A line of text to type, in the style of the interface that is up.
class PromptTextField extends StatelessWidget {
  const PromptTextField({
    super.key,
    required this.controller,
    this.placeholder = '',
    this.onSubmitted,
    this.onChanged,
    this.autofocus = false,
    this.numeric = false,
  });

  final TextEditingController controller;
  final String placeholder;
  final ValueChanged<String>? onSubmitted;
  final ValueChanged<String>? onChanged;
  final bool autofocus;
  final bool numeric;

  @override
  Widget build(BuildContext context) {
    if (usesMobileInterface) {
      return TextField(
        controller: controller,
        autofocus: autofocus,
        keyboardType: numeric ? TextInputType.number : TextInputType.text,
        decoration: InputDecoration(hintText: placeholder),
        onSubmitted: onSubmitted,
        onChanged: onChanged,
      );
    }
    return BirdTextField(
      controller: controller,
      placeholder: placeholder,
      autofocus: autofocus,
      keepFocusOnSubmit: true,
      onSubmitted: onSubmitted,
      onChanged: onChanged,
    );
  }
}
