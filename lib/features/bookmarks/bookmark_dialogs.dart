import 'package:bird_core/bird_core.dart';
import 'package:bird_ui/bird_ui.dart';
import 'package:flutter/widgets.dart';

/// What a bookmark dialog was left saying. [url] is empty for a folder.
typedef BookmarkFields = ({String title, String url, String folderId});

/// Chooses a folder from all of them, indented as they are nested.
class BookmarkFolderSelect extends StatelessWidget {
  const BookmarkFolderSelect({
    super.key,
    required this.tree,
    required this.value,
    required this.onChanged,
    this.without,
  });

  final BookmarkTree tree;
  final String value;
  final ValueChanged<String> onChanged;

  /// A folder that cannot be chosen, nor anything in it: the one being moved.
  final String? without;

  @override
  Widget build(BuildContext context) {
    final folders = tree.folders(without: without);
    return BirdSelect<String>(
      semanticLabel: 'Folder',
      value: tree.folder(value) == null ? kBookmarkRootId : value,
      options: [
        for (final entry in folders)
          BirdOption(
            entry.folder.id,
            '${' ' * entry.depth}${entry.folder.label}',
          ),
      ],
      onChanged: onChanged,
    );
  }
}

/// Asks for a bookmark's name, address and folder, or, where [isFolder], a
/// folder's name and the folder it is in. Null if the user would not say.
Future<BookmarkFields?> showBookmarkDialog(
  BuildContext context, {
  required String heading,
  required BookmarkTree tree,
  required bool isFolder,
  String title = '',
  String url = '',
  String folderId = kBookmarkRootId,
  String? movingId,
  String confirmLabel = 'Save',
}) {
  return showBirdDialog<BookmarkFields>(
    context: context,
    builder: (context) => _BookmarkDialog(
      heading: heading,
      tree: tree,
      isFolder: isFolder,
      title: title,
      url: url,
      folderId: folderId,
      movingId: movingId,
      confirmLabel: confirmLabel,
    ),
  );
}

class _BookmarkDialog extends StatefulWidget {
  const _BookmarkDialog({
    required this.heading,
    required this.tree,
    required this.isFolder,
    required this.title,
    required this.url,
    required this.folderId,
    required this.movingId,
    required this.confirmLabel,
  });

  final String heading;
  final BookmarkTree tree;
  final bool isFolder;
  final String title;
  final String url;
  final String folderId;
  final String? movingId;
  final String confirmLabel;

  @override
  State<_BookmarkDialog> createState() => _BookmarkDialogState();
}

class _BookmarkDialogState extends State<_BookmarkDialog> {
  late final TextEditingController _title =
      TextEditingController(text: widget.title)
        ..selection = TextSelection(
          baseOffset: 0,
          extentOffset: widget.title.length,
        );
  late final TextEditingController _url = TextEditingController(
    text: widget.url,
  );
  late String _folderId = widget.folderId;
  String? _urlError;

  @override
  void dispose() {
    _title.dispose();
    _url.dispose();
    super.dispose();
  }

  void _confirm() {
    var url = '';
    if (!widget.isFolder) {
      url = _url.text.trim();
      if (url.isEmpty) {
        setState(() => _urlError = 'Enter an address.');
        return;
      }
      if (!(Uri.tryParse(url)?.hasScheme ?? false)) url = 'https://$url';
    }
    Navigator.of(
      context,
    ).pop((title: _title.text.trim(), url: url, folderId: _folderId));
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.bird;
    Widget labelled(String label, Widget child) => Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            label,
            style: context.birdText(
              color: colors.textSecondary,
              size: BirdTextSize.small,
            ),
          ),
          const SizedBox(height: 4),
          child,
        ],
      ),
    );

    return BirdDialog(
      title: widget.heading,
      width: 400,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          labelled(
            'Name',
            BirdTextField(
              controller: _title,
              semanticLabel: 'Name',
              autofocus: true,
              keepFocusOnSubmit: true,
              onSubmitted: (_) => _confirm(),
            ),
          ),
          if (!widget.isFolder)
            labelled(
              'Address',
              BirdTextField(
                controller: _url,
                semanticLabel: 'Address',
                errorText: _urlError,
                keepFocusOnSubmit: true,
                onSubmitted: (_) => _confirm(),
              ),
            ),
          labelled(
            'Folder',
            Align(
              alignment: Alignment.centerLeft,
              child: BookmarkFolderSelect(
                tree: widget.tree,
                value: _folderId,
                without: widget.movingId,
                onChanged: (id) => setState(() => _folderId = id),
              ),
            ),
          ),
        ],
      ),
      actions: [
        BirdDialogAction(
          'Cancel',
          onPressed: () => Navigator.of(context).pop(),
        ),
        BirdDialogAction(
          widget.confirmLabel,
          kind: BirdButtonKind.primary,
          isDefault: true,
          onPressed: _confirm,
        ),
      ],
    );
  }
}
