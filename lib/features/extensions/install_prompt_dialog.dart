import 'package:bird_ui/bird_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:ladybird/ladybird.dart';

/// Asks the user whether to add or update an extension, showing what it asks
/// for. Returns true when they approve.
Future<bool> showInstallPrompt(
  BuildContext context,
  ExtensionInstallPrompt prompt,
) async {
  final approved = await showBirdDialog<bool>(
    context: context,
    builder: (context) => _PromptDialog(
      title: prompt.title,
      lines: [
        if (prompt.versionLine.isNotEmpty) prompt.versionLine,
        prompt.intro,
      ],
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
    ),
  );
  return approved ?? false;
}

/// Asks whether an extension may have more than it started with.
Future<bool> showPermissionPrompt(
  BuildContext context,
  ExtensionPermissionPrompt prompt,
) async {
  final approved = await showBirdDialog<bool>(
    context: context,
    builder: (context) => _PromptDialog(
      title: prompt.title,
      lines: [prompt.intro],
      groups: prompt.groups,
      warnings: const [],
      accept: 'Allow',
    ),
  );
  return approved ?? false;
}

/// Tells the user how an install went.
Future<void> showExtensionNotice(
  BuildContext context,
  String title,
  String text,
) async {
  await showBirdDialog<void>(
    context: context,
    builder: (context) => BirdDialog(
      leading: const BirdIcon(BirdGlyph.extension, size: 20),
      title: title,
      content: Text(text, style: context.birdText(height: 1.4)),
      actions: [
        BirdDialogAction(
          'OK',
          autofocus: true,
          kind: BirdButtonKind.primary,
          onPressed: () => Navigator.of(context).pop(),
        ),
      ],
    ),
  );
}

class _PromptDialog extends StatelessWidget {
  const _PromptDialog({
    required this.title,
    required this.lines,
    required this.groups,
    required this.warnings,
    required this.accept,
    this.keptIntro,
    this.keptGroups = const [],
  });

  final String title;
  final List<String> lines;
  final List<ExtensionPermissionGroup> groups;
  final String? keptIntro;
  final List<ExtensionPermissionGroup> keptGroups;
  final List<String> warnings;
  final String accept;

  @override
  Widget build(BuildContext context) {
    final body = context.birdText(height: 1.4);
    final quiet = context.birdText(
      color: context.bird.textSecondary,
      size: BirdTextSize.small,
    );

    Widget groupList(List<ExtensionPermissionGroup> list) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final group in list) ...[
          if (group.heading.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4, bottom: 2),
              child: Text(
                group.heading,
                style: context.birdText(weight: FontWeight.w600),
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

    return BirdDialog(
      leading: const BirdIcon(BirdGlyph.extension, size: 20),
      title: title,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final line in lines.where((line) => line.isNotEmpty)) ...[
            Text(line, style: body),
            const SizedBox(height: 8),
          ],
          if (groups.isNotEmpty) groupList(groups),
          if (keptIntro != null && keptGroups.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(keptIntro!, style: quiet),
            groupList(keptGroups),
          ],
          for (final warning in warnings.where((text) => text.isNotEmpty)) ...[
            const SizedBox(height: 8),
            Text(warning, style: quiet),
          ],
        ],
      ),
      // No default: a key already on its way must not add anything.
      actions: [
        BirdDialogAction(
          'Cancel',
          autofocus: true,
          onPressed: () => Navigator.of(context).pop(false),
        ),
        BirdDialogAction(
          accept,
          kind: BirdButtonKind.primary,
          onPressed: () => Navigator.of(context).pop(true),
        ),
      ],
    );
  }
}
