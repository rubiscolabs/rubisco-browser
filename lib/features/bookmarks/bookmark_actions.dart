import 'package:bird_core/bird_core.dart';
import 'package:bird_ui/bird_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ladybird/ladybird.dart';
import 'package:rubisco_browser/features/bookmarks/bookmark_dialogs.dart';
import 'package:rubisco_browser/features/browser/state/omnibox_state.dart';
import 'package:rubisco_browser/features/windows/browser_shell.dart';
import 'package:rubisco_browser/features/windows/window_scope.dart';

const String kBookmarksUrl = 'about:bookmarks';

/// How many tabs "Open All" opens without asking first.
const int _openAllWithoutAsking = 15;

enum BookmarkOpenIn { currentTab, newTab, newBackgroundTab, newWindow }

/// Where a click with the keys held now opens a page, as browsers have it.
BookmarkOpenIn bookmarkOpenInForClick() {
  final keyboard = HardwareKeyboard.instance;
  if (keyboard.isMetaPressed || keyboard.isControlPressed) {
    return keyboard.isShiftPressed
        ? BookmarkOpenIn.newTab
        : BookmarkOpenIn.newBackgroundTab;
  }
  return keyboard.isShiftPressed
      ? BookmarkOpenIn.newWindow
      : BookmarkOpenIn.currentTab;
}

/// What the user does with bookmarks, wherever they are shown from.
///
/// [context] must outlive the menus and rows that ask: dialogs hang from it.
class BookmarkActions {
  BookmarkActions({
    required this.context,
    required this.tab,
    required this.navigate,
  });

  final BuildContext context;

  /// The tab being looked at.
  final LadybirdController tab;

  /// Goes to an address in [tab].
  final ValueChanged<String> navigate;

  ProviderContainer get _container =>
      ProviderScope.containerOf(context, listen: false);

  BookmarkStore get store => _container.read(bookmarkStoreProvider);

  BrowserShell get _shell => _container.read(browserShellProvider);

  /// Makes sure the profile's file has been read before it is added to.
  void _open() =>
      _container.read(browserOmniboxProvider.notifier).refreshBookmarks(tab);

  void open(BookmarkLink link, [BookmarkOpenIn? where]) {
    switch (where ?? bookmarkOpenInForClick()) {
      case BookmarkOpenIn.currentTab:
        navigate(link.url);
      case BookmarkOpenIn.newTab:
        _openTab(link.url, activate: true);
      case BookmarkOpenIn.newBackgroundTab:
        _openTab(link.url, activate: false);
      case BookmarkOpenIn.newWindow:
        if (_shell.supportsMultipleWindows) {
          _shell.openWindow(url: link.url);
        } else {
          _openTab(link.url, activate: true);
        }
    }
  }

  void _openTab(String url, {required bool activate}) => _shell.openTab(
    windowId: BrowserWindowScope.of(context),
    url: url,
    activate: activate,
  );

  Future<void> openAll(BookmarkFolder folder) async {
    final links = folder.links;
    if (links.length > _openAllWithoutAsking) {
      final confirmed = await showBirdConfirm(
        context,
        title: 'Open ${links.length} tabs?',
        message:
            'Every bookmark in “${folder.label}” opens in a tab of its own.',
        confirmLabel: 'Open All',
      );
      if (!confirmed || !context.mounted) return;
    }
    for (final link in links) {
      _openTab(link.url, activate: false);
    }
  }

  Future<void> addBookmark({
    String folderId = kBookmarkRootId,
    String? beforeId,
  }) async {
    _open();
    // Taken now: what asked may be gone by the time the dialog is.
    final store = this.store;
    final url = tab.urlNotifier.value;
    final isPage = url.startsWith('http') || url.startsWith('file:');
    final faviconHash = isPage ? tab.getViewFaviconHash() : null;
    final fields = await showBookmarkDialog(
      context,
      heading: 'Add Bookmark',
      tree: store.tree,
      isFolder: false,
      title: isPage ? tab.titleNotifier.value : '',
      url: isPage ? url : '',
      folderId: folderId,
      confirmLabel: 'Add',
    );
    if (fields == null) return;
    store.addLink(
      url: fields.url,
      title: fields.title,
      // The icon is the page's, so only for as long as the address is.
      faviconHash: fields.url == url ? faviconHash : null,
      folderId: fields.folderId,
      beforeId: fields.folderId == folderId ? beforeId : null,
    );
  }

  Future<void> addFolder({
    String folderId = kBookmarkRootId,
    String? beforeId,
  }) async {
    _open();
    final store = this.store;
    final fields = await showBookmarkDialog(
      context,
      heading: 'New Folder',
      tree: store.tree,
      isFolder: true,
      title: 'New folder',
      folderId: folderId,
      confirmLabel: 'Create',
    );
    if (fields == null) return;
    store.addFolder(
      title: fields.title,
      folderId: fields.folderId,
      beforeId: fields.folderId == folderId ? beforeId : null,
    );
  }

  Future<void> edit(String id) async {
    final store = this.store;
    final tree = store.tree;
    final node = tree.node(id);
    final parent = tree.parentOf(id);
    if (node == null || parent == null) return;
    final isFolder = node is BookmarkFolder;
    final fields = await showBookmarkDialog(
      context,
      heading: isFolder ? 'Edit Folder' : 'Edit Bookmark',
      tree: tree,
      isFolder: isFolder,
      title: node.title,
      url: node is BookmarkLink ? node.url : '',
      folderId: parent.id,
      movingId: id,
    );
    if (fields == null) return;
    store.update(id, title: fields.title, url: isFolder ? null : fields.url);
    if (fields.folderId != parent.id) {
      store.move(id, folderId: fields.folderId);
    }
  }

  /// Removes a bookmark or folder, asking first where a folder is not empty.
  Future<void> delete(String id) async {
    final store = this.store;
    final node = store.tree.node(id);
    if (node == null) return;
    if (node is BookmarkFolder && node.children.isNotEmpty) {
      final count = store.tree.linksIn(node).length;
      final confirmed = await showBirdConfirm(
        context,
        title: 'Delete “${node.label}”?',
        message: count == 1
            ? 'The folder and the bookmark in it will be deleted.'
            : 'The folder and the $count bookmarks in it will be deleted.',
        confirmLabel: 'Delete',
        destructive: true,
      );
      if (!confirmed) return;
    }
    store.remove(id);
  }

  void manage() {
    if (tab.isOnBookmarksPage) return;
    if (tab.isOnNewTabPage) {
      navigate(kBookmarksUrl);
    } else {
      _openTab(kBookmarksUrl, activate: true);
    }
  }

  /// The menu of a bookmark or folder, or, where [node] is null, of the blank
  /// space of [folderId]. [beforeRun] is called before anything chosen is done,
  /// to put away what the menu came from.
  Future<void> showMenu(
    Offset position, {
    BookmarkNode? node,
    String folderId = kBookmarkRootId,
    VoidCallback? beforeRun,
  }) {
    _open();
    final tree = store.tree;
    final multiWindow = _shell.supportsMultipleWindows;
    final parentId = node == null
        ? folderId
        : tree.parentOf(node.id)?.id ?? kBookmarkRootId;
    // What is added from a bookmark's menu goes after it; from a folder's,
    // into it.
    final addTo = node is BookmarkFolder ? node.id : parentId;
    final before = node is BookmarkLink
        ? tree.idAfter(parentId, node.id)
        : null;

    BirdMenuItem item(String label, VoidCallback run, {bool enabled = true}) =>
        BirdMenuItem(
          label,
          enabled: enabled,
          onSelected: () {
            beforeRun?.call();
            run();
          },
        );

    return showBirdMenu(context, position, [
      if (node is BookmarkLink) ...[
        item('Open in New Tab', () => open(node, BookmarkOpenIn.newTab)),
        if (multiWindow)
          item(
            'Open in New Window',
            () => open(node, BookmarkOpenIn.newWindow),
          ),
        const BirdMenuItem.separator(),
        item('Edit…', () => edit(node.id)),
        item(
          'Copy Address',
          () => Clipboard.setData(ClipboardData(text: node.url)),
        ),
        item('Delete', () => delete(node.id)),
        const BirdMenuItem.separator(),
      ],
      if (node is BookmarkFolder) ...[
        item(
          'Open All (${node.links.length})',
          () => openAll(node),
          enabled: node.links.isNotEmpty,
        ),
        const BirdMenuItem.separator(),
        item('Edit…', () => edit(node.id)),
        item(
          'Sort by Name',
          () => store.sortByName(node.id),
          enabled: node.children.length > 1,
        ),
        item('Delete', () => delete(node.id)),
        const BirdMenuItem.separator(),
      ],
      item(
        'Add Bookmark…',
        () => addBookmark(folderId: addTo, beforeId: before),
      ),
      item('New Folder…', () => addFolder(folderId: addTo, beforeId: before)),
      if (!tab.isOnBookmarksPage) ...[
        const BirdMenuItem.separator(),
        item('Manage Bookmarks', manage),
      ],
    ]);
  }
}
