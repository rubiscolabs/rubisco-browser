import 'package:bird_core/bird_core.dart';
import 'package:bird_ui/bird_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ladybird/ladybird.dart';
import 'package:rubisco_browser/features/bookmarks/bookmark_dialogs.dart';
import 'package:rubisco_browser/features/bookmarks/bookmark_edit_requests.dart';
import 'package:rubisco_browser/features/browser/state/omnibox_state.dart';

// Where the last bookmark was put is where the next one goes.
String _lastFolderId = kBookmarkRootId;

/// The star beside the address: bookmarks the page, and shows its bookmark for
/// its name and folder to be changed, or for it to be removed.
class BookmarkStarButton extends ConsumerStatefulWidget {
  const BookmarkStarButton({super.key, required this.tab});

  final LadybirdController tab;

  @override
  ConsumerState<BookmarkStarButton> createState() => _BookmarkStarButtonState();
}

class _BookmarkStarButtonState extends ConsumerState<BookmarkStarButton> {
  final OverlayPortalController _popover = OverlayPortalController();
  final TextEditingController _name = TextEditingController();
  final FocusNode _nameFocus = FocusNode(debugLabel: 'bookmark name');

  /// The bookmark the popover is about.
  String? _editing;
  String _folderId = kBookmarkRootId;
  bool _justAdded = false;

  @override
  void initState() {
    super.initState();
    BookmarkEditRequests.instance.addHandler(_onRequest);
  }

  @override
  void didUpdateWidget(BookmarkStarButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Another tab's page is another bookmark's business. Not while this is
    // being built, when providers cannot change.
    if (oldWidget.tab != widget.tab && _popover.isShowing) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _close();
      });
    }
  }

  @override
  void dispose() {
    BookmarkEditRequests.instance.removeHandler(_onRequest);
    _name.dispose();
    _nameFocus.dispose();
    super.dispose();
  }

  bool get _canBookmark {
    final url = widget.tab.urlNotifier.value.trim();
    return url.isNotEmpty &&
        url != 'about:blank' &&
        !widget.tab.isOnNewTabPage &&
        !widget.tab.isOnBookmarksPage;
  }

  bool _onRequest(int viewId) {
    if (!mounted || viewId != widget.tab.viewId || !_canBookmark) return false;
    _show();
    return true;
  }

  void _show() {
    final omnibox = ref.read(browserOmniboxProvider.notifier);
    omnibox.refreshBookmarks(widget.tab);

    var id = omnibox.bookmarkFor(widget.tab)?.id;
    _justAdded = id == null;
    id ??= omnibox.addBookmarkForView(widget.tab, folderId: _lastFolderId);
    if (id == null) return;

    final tree = ref.read(bookmarkStoreProvider).tree;
    final node = tree.node(id);
    if (node == null) return;
    _editing = id;
    _folderId = tree.parentOf(id)?.id ?? kBookmarkRootId;
    _name.text = node.title;
    _name.selection = TextSelection(
      baseOffset: 0,
      extentOffset: _name.text.length,
    );
    setState(() {});
    _popover.show();
    // Asked for outright: the field's autofocus gives way to a page that has
    // the keyboard.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _popover.isShowing) _nameFocus.requestFocus();
    });
  }

  // Puts what the popover says into the bookmark.
  void _apply() {
    final id = _editing;
    _editing = null;
    if (id == null) return;
    final store = ref.read(bookmarkStoreProvider);
    if (store.tree.node(id) == null) return;
    store.update(id, title: _name.text);
    if (store.tree.parentOf(id)?.id != _folderId) {
      store.move(id, folderId: _folderId);
    }
  }

  void _close() {
    _apply();
    if (_popover.isShowing) _popover.hide();
  }

  void _remove() {
    final id = _editing;
    _editing = null;
    if (id != null) ref.read(bookmarkStoreProvider).remove(id);
    _popover.hide();
  }

  void _choose(String folderId) {
    _lastFolderId = folderId;
    setState(() => _folderId = folderId);
  }

  Future<void> _newFolder() async {
    final store = ref.read(bookmarkStoreProvider);
    final fields = await showBookmarkDialog(
      context,
      heading: 'New Folder',
      tree: store.tree,
      isFolder: true,
      title: 'New folder',
      folderId: _folderId,
      confirmLabel: 'Create',
    );
    if (fields == null) return;
    final id = store.addFolder(title: fields.title, folderId: fields.folderId);
    if (id != null && mounted) _choose(id);
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.bird;
    // The star follows the bookmarks, whoever changes them.
    ref.watch(browserOmniboxProvider.select((state) => state.bookmarkTree));

    return BirdPopover(
      controller: _popover,
      onDismiss: _apply,
      popoverBuilder: _buildPopover,
      child: ValueListenableBuilder<String>(
        valueListenable: widget.tab.urlNotifier,
        builder: (context, url, child) {
          final bookmarked =
              ref
                  .read(browserOmniboxProvider.notifier)
                  .bookmarkFor(widget.tab) !=
              null;
          return BirdToolbarButton(
            glyph: bookmarked ? BirdGlyph.starFilled : BirdGlyph.star,
            color: bookmarked ? colors.link : null,
            tooltip: bookmarked ? 'Edit bookmark' : 'Add bookmark',
            onPressed: !_canBookmark
                ? null
                : () => _popover.isShowing ? _close() : _show(),
          );
        },
      ),
    );
  }

  Widget _buildPopover(BuildContext context) {
    final colors = context.bird;
    final tree = ref.read(bookmarkStoreProvider).tree;
    final label = context.birdText(
      color: colors.textSecondary,
      size: BirdTextSize.small,
    );

    return BirdPanel(
      width: 300,
      padding: const EdgeInsets.all(12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            _justAdded ? 'Bookmark added' : 'Edit bookmark',
            style: context.birdText(weight: FontWeight.w600),
          ),
          const SizedBox(height: 10),
          Text('Name', style: label),
          const SizedBox(height: 4),
          BirdTextField(
            controller: _name,
            focusNode: _nameFocus,
            semanticLabel: 'Name',
            keepFocusOnSubmit: true,
            onSubmitted: (_) => _close(),
          ),
          const SizedBox(height: 10),
          Text('Folder', style: label),
          const SizedBox(height: 4),
          Row(
            children: [
              Expanded(
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: BookmarkFolderSelect(
                    tree: tree,
                    value: _folderId,
                    onChanged: _choose,
                  ),
                ),
              ),
              BirdToolbarButton(
                glyph: BirdGlyph.plus,
                size: 28,
                iconSize: 13,
                tooltip: 'New folder',
                onPressed: _newFolder,
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              BirdButton('Remove', onPressed: _remove),
              const SizedBox(width: 4),
              BirdButton.primary('Done', onPressed: _close),
            ],
          ),
        ],
      ),
    );
  }
}
