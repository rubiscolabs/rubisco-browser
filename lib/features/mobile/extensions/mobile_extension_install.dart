import 'package:bird_core/bird_core.dart';
import 'package:bird_extensions/bird_extensions.dart';
import 'package:ladybird/ladybird.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rubisco_browser/features/mobile/theme/mobile_theme.dart';

/// How adding an extension went, to be told to the user.
typedef ExtensionOutcome = ({String message, bool failed});

/// Whether [url] is the page of one add-on on addons.mozilla.org, which can be
/// added from where it is.
bool isAddonPage(String url) {
  final uri = Uri.tryParse(url);
  if (uri == null || uri.host != 'addons.mozilla.org') return false;
  final segments = uri.pathSegments;
  final addon = segments.indexOf('addon');
  return addon >= 0 &&
      addon + 1 < segments.length &&
      segments[addon + 1].isNotEmpty;
}

String describeExtensionError(Object error) => switch (error) {
  AmoInputException(:final message) => message,
  AmoException(:final message) => message,
  FetchException(:final message) => message,
  _ => '$error',
};

/// Gets the add-on [input] names, a link or a name, which the engine then asks
/// the user about.
Future<ExtensionOutcome> addExtension(
  ExtensionService service,
  String input,
) async {
  try {
    final name = await service.installFromAmo(input);
    return (message: 'Got $name', failed: false);
  } on Object catch (error) {
    return (message: describeExtensionError(error), failed: true);
  }
}

Widget _groups(
  BuildContext context,
  List<ExtensionPermissionGroup> groups,
  TextStyle body,
) => Column(
  crossAxisAlignment: CrossAxisAlignment.start,
  children: [
    for (final group in groups) ...[
      if (group.heading.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 4, bottom: 2),
          child: Text(
            group.heading,
            style: body.copyWith(fontWeight: FontWeight.w600),
          ),
        ),
      for (final line in group.lines)
        Padding(
          padding: const EdgeInsets.only(bottom: 4),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('•  ', style: body),
              Expanded(child: Text(line, style: body)),
            ],
          ),
        ),
    ],
  ],
);

Future<bool> _ask(
  BuildContext context, {
  required String title,
  required List<String> lines,
  required List<ExtensionPermissionGroup> groups,
  required List<String> warnings,
  required String accept,
  String? keptIntro,
  List<ExtensionPermissionGroup> keptGroups = const [],
}) async {
  final approved = await showDialog<bool>(
    context: context,
    builder: (context) {
      final colors = context.mobile;
      final body = TextStyle(fontSize: 14.5, height: 1.4, color: colors.text);
      final quiet = TextStyle(
        fontSize: 13,
        height: 1.4,
        color: colors.textSecondary,
      );
      return AlertDialog(
        icon: const Icon(Icons.extension_rounded),
        title: Text(title),
        scrollable: true,
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final line in lines.where((line) => line.isNotEmpty)) ...[
              Text(line, style: body),
              const SizedBox(height: 8),
            ],
            if (groups.isNotEmpty) _groups(context, groups, body),
            if (keptIntro != null && keptGroups.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(keptIntro, style: quiet),
              _groups(context, keptGroups, body),
            ],
            for (final warning in warnings.where(
              (text) => text.isNotEmpty,
            )) ...[const SizedBox(height: 8), Text(warning, style: quiet)],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(accept),
          ),
        ],
      );
    },
  );
  return approved ?? false;
}

/// Asks whether to add or update an extension, showing what it asks for.
Future<bool> showMobileInstallPrompt(
  BuildContext context,
  ExtensionInstallPrompt prompt,
) => _ask(
  context,
  title: prompt.title,
  lines: [if (prompt.versionLine.isNotEmpty) prompt.versionLine, prompt.intro],
  groups: prompt.groups,
  keptIntro: prompt.keptIntro,
  keptGroups: prompt.keptGroups,
  warnings: [
    if (prompt.replacesFolderCopy)
      'This replaces a copy loaded from a folder, and deletes its data.',
    if (!prompt.isSigned) 'It is not signed by Mozilla.',
    prompt.notice,
  ],
  accept: prompt.isUpdate ? 'Update' : 'Add',
);

/// Asks whether an extension may have more than it started with.
Future<bool> showMobilePermissionPrompt(
  BuildContext context,
  ExtensionPermissionPrompt prompt,
) => _ask(
  context,
  title: prompt.title,
  lines: [prompt.intro],
  groups: prompt.groups,
  warnings: const [],
  accept: 'Allow',
);

/// Tells the user how an install went.
Future<void> showMobileExtensionNotice(
  BuildContext context,
  String title,
  String text,
) => showDialog<void>(
  context: context,
  builder: (context) => AlertDialog(
    icon: const Icon(Icons.extension_rounded),
    title: Text(title),
    content: Text(text),
    actions: [
      FilledButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('OK'),
      ),
    ],
  ),
);
