import 'package:bird_core/bird_core.dart';
import 'package:bird_ui/bird_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ladybird/ladybird.dart';
import 'package:rubisco_browser/features/bookmarks/bookmark_actions.dart';
import 'package:rubisco_browser/features/bookmarks/bookmark_drag.dart';
import 'package:rubisco_browser/features/bookmarks/bookmark_icon.dart';
import 'package:rubisco_browser/features/browser/state/omnibox_state.dart';

const double _sidebarWidth = 220;
const double _contentWidth = 760;
const double _rowHeight = 32;

/// The bookmark manager, drawn over the engine's own page at
/// `about:bookmarks` as the settings are over theirs.
class BookmarkManagerPage extends ConsumerStatefulWidget {
  const BookmarkManagerPage({super.key, required this.tab});

  final LadybirdController tab;

  @override
  ConsumerState<BookmarkManagerPage> createState() =>
      _BookmarkManagerPageState();
}

class _BookmarkManagerPageState extends ConsumerState<BookmarkManagerPage> {
  final FocusNode _pageFocus = FocusNode(debugLabel: 'Bookmarks');
  final TextEditingController _search = TextEditingController();
  String _folderId = kBookmarkRootId;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.read(browserOmniboxProvider.notifier).refreshBookmarks(widget.tab);
    });
  }

  @override
  void dispose() {
    _pageFocus.dispose();
    _search.dispose();
    super.dispose();
  }

  void _show(String folderId) {
    _search.clear();
    setState(() => _folderId = folderId);
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.bird;
    final tree = ref.watch(
      browserOmniboxProvider.select((state) => state.bookmarkTree),
    );
    // The folder on show may have been deleted from elsewhere.
    final folder = tree.folder(_folderId) ?? tree.root;
    final actions = BookmarkActions(
      context: context,
      tab: widget.tab,
      navigate: widget.tab.navigate,
    );
    final query = _search.text.trim();
    final shown = query.isEmpty ? folder.children : tree.search(query);

    // Opaque, so that nothing reaches the page underneath, and focusable, so
    // that the keyboard is not left with it.
    return ColoredBox(
      color: colors.toolbar,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _pageFocus.requestFocus,
        child: Focus(
          focusNode: _pageFocus,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                width: _sidebarWidth,
                child: _Folders(
                  tree: tree,
                  selected: query.isEmpty ? folder.id : null,
                  actions: actions,
                  onChosen: _show,
                ),
              ),
              Container(width: 1, color: colors.separator),
              Expanded(
                child: Align(
                  alignment: Alignment.topCenter,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: _contentWidth),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          BirdSearchField(
                            controller: _search,
                            placeholder: 'Search bookmarks',
                            onChanged: (_) => setState(() {}),
                          ),
                          const SizedBox(height: 12),
                          _header(context, tree, folder, actions, query),
                          const SizedBox(height: 8),
                          const BirdSeparator(),
                          Expanded(
                            child: _list(
                              context,
                              tree,
                              folder,
                              actions,
                              shown,
                              searching: query.isNotEmpty,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _header(
    BuildContext context,
    BookmarkTree tree,
    BookmarkFolder folder,
    BookmarkActions actions,
    String query,
  ) {
    final colors = context.bird;
    final path = [...tree.pathTo(folder.id), folder];
    return Row(
      children: [
        Expanded(
          child: query.isNotEmpty
              ? Text(
                  'Search results',
                  style: context.birdText(weight: FontWeight.w600),
                )
              : Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 4,
                  children: [
                    for (final (index, step) in path.indexed) ...[
                      if (index > 0)
                        BirdIcon(
                          BirdGlyph.chevronRight,
                          size: 10,
                          color: colors.textSecondary,
                        ),
                      index == path.length - 1
                          ? Text(
                              step.label,
                              style: context.birdText(weight: FontWeight.w600),
                            )
                          : BirdLink(
                              step.label,
                              onPressed: () => _show(step.id),
                            ),
                    ],
                  ],
                ),
        ),
        const SizedBox(width: 8),
        BirdButton(
          'New Folder',
          small: true,
          onPressed: () => actions.addFolder(folderId: folder.id),
        ),
        const SizedBox(width: 4),
        BirdButton(
          'Add Bookmark',
          small: true,
          onPressed: () => actions.addBookmark(folderId: folder.id),
        ),
      ],
    );
  }

  Widget _list(
    BuildContext context,
    BookmarkTree tree,
    BookmarkFolder folder,
    BookmarkActions actions,
    List<BookmarkNode> shown, {
    required bool searching,
  }) {
    Widget row(BookmarkNode node) => _Row(
      key: ValueKey(node.id),
      tree: tree,
      node: node,
      actions: actions,
      // Results come from everywhere, so they say where from, and their
      // order is not one to change.
      location: searching
          ? tree.pathTo(node.id).map((folder) => folder.label).join(' › ')
          : null,
      onOpenFolder: _show,
    );

    final list = ListView.builder(
      padding: const EdgeInsets.symmetric(vertical: 6),
      // One more, for the room under the last.
      itemCount: shown.length + 1,
      itemBuilder: (context, index) {
        if (index < shown.length) return row(shown[index]);
        if (shown.isEmpty) {
          return BirdPlaceholder(
            searching ? 'Nothing matches your search' : 'This folder is empty',
          );
        }
        return const SizedBox(height: 48);
      },
    );
    if (searching) return list;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onSecondaryTapDown: (details) =>
          actions.showMenu(details.globalPosition, folderId: folder.id),
      child: BookmarkDropArea(
        tree: tree,
        folderId: folder.id,
        store: actions.store,
        showLine: false,
        child: list,
      ),
    );
  }
}

/// Every folder, as they are nested, to choose from and to drop things into.
class _Folders extends StatelessWidget {
  const _Folders({
    required this.tree,
    required this.selected,
    required this.actions,
    required this.onChosen,
  });

  final BookmarkTree tree;
  final String? selected;
  final BookmarkActions actions;
  final ValueChanged<String> onChosen;

  @override
  Widget build(BuildContext context) {
    final colors = context.bird;
    final folders = tree.folders();
    return ListView.builder(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 16),
      itemCount: folders.length,
      itemBuilder: (context, index) {
        final (folder, depth) = (folders[index].folder, folders[index].depth);
        final isSelected = folder.id == selected;
        Widget row = BirdPressable(
          onPressed: () => onChosen(folder.id),
          onSecondaryTapDown: folder.isRoot
              ? null
              : (details) =>
                    actions.showMenu(details.globalPosition, node: folder),
          builder: (context, state) => BirdFocusRing(
            visible: state.focused,
            child: Container(
              height: 28,
              padding: EdgeInsets.only(left: 8 + depth * 14, right: 8),
              decoration: BoxDecoration(
                color: isSelected
                    ? colors.pressed
                    : (state.hovered ? colors.hover : null),
                borderRadius: BorderRadius.circular(BirdRadius.control),
              ),
              child: Row(
                children: [
                  BookmarkIcon(folder),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      folder.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.birdText(size: BirdTextSize.small),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        if (folder.isRoot) {
          return BookmarkDropArea(
            tree: tree,
            folderId: folder.id,
            store: actions.store,
            showLine: false,
            child: row,
          );
        }
        row = BookmarkDropTarget(
          tree: tree,
          node: folder,
          store: actions.store,
          intoOnly: true,
          child: row,
        );
        return BookmarkDraggable(node: folder, child: row);
      },
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({
    super.key,
    required this.tree,
    required this.node,
    required this.actions,
    required this.location,
    required this.onOpenFolder,
  });

  final BookmarkTree tree;
  final BookmarkNode node;
  final BookmarkActions actions;

  /// Set among search results.
  final String? location;
  final ValueChanged<String> onOpenFolder;

  void _activate() {
    switch (node) {
      case BookmarkFolder():
        onOpenFolder(node.id);
      case final BookmarkLink link:
        actions.open(link);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.bird;
    final node = this.node;
    final secondary = context.birdText(
      color: colors.textSecondary,
      size: BirdTextSize.small,
    );
    final detail = switch (node) {
      BookmarkLink() => node.url,
      BookmarkFolder() =>
        node.children.length == 1 ? '1 item' : '${node.children.length} items',
    };

    final row = Row(
      children: [
        Expanded(
          child: GestureDetector(
            onTertiaryTapUp: node is BookmarkLink
                ? (_) => actions.open(node, BookmarkOpenIn.newBackgroundTab)
                : null,
            child: BirdPressable(
              onPressed: _activate,
              onSecondaryTapDown: (details) =>
                  actions.showMenu(details.globalPosition, node: node),
              builder: (context, state) => BirdFocusRing(
                visible: state.focused,
                child: Container(
                  height: _rowHeight,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  decoration: BoxDecoration(
                    color: state.pressed
                        ? colors.pressed
                        : (state.hovered ? colors.hover : null),
                    borderRadius: BorderRadius.circular(BirdRadius.control),
                  ),
                  child: Row(
                    children: [
                      BookmarkIcon(node, size: 16),
                      const SizedBox(width: 10),
                      Expanded(
                        flex: 3,
                        child: Text(
                          node.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: context.birdText(),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        flex: 2,
                        child: Text(
                          location ?? detail,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: secondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 2),
        Builder(
          builder: (context) => BirdToolbarButton(
            glyph: BirdGlyph.meatball,
            size: 26,
            iconSize: 13,
            tooltip: 'More',
            onPressed: () {
              final box = context.findRenderObject()! as RenderBox;
              actions.showMenu(
                box.localToGlobal(Offset(0, box.size.height)),
                node: node,
              );
            },
          ),
        ),
      ],
    );

    if (location != null) return row;
    return BookmarkDraggable(
      node: node,
      child: BookmarkDropTarget(
        tree: tree,
        node: node,
        store: actions.store,
        child: row,
      ),
    );
  }
}
