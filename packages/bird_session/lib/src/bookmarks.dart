import 'dart:convert';
import 'dart:io';
import 'dart:math';

/// The id of the folder that holds everything else, which is what the
/// bookmarks bar shows. It is the file's own list, not an item in it.
const String kBookmarkRootId = '';

/// A bookmark as a flat list shows it: the page, its title, and the base64 PNG
/// of its favicon when the engine still has one.
class BirdBookmark {
  const BirdBookmark({required this.url, required this.title, this.favicon});

  final String url;
  final String title;
  final String? favicon;
}

/// A page or a folder of them, as it was when the [BookmarkTree] was taken.
sealed class BookmarkNode {
  const BookmarkNode({required this.id, required this.title});

  final String id;

  /// As it was given, which may be empty. [label] is what to show.
  final String title;

  String get label;
}

final class BookmarkLink extends BookmarkNode {
  const BookmarkLink({
    required super.id,
    required super.title,
    required this.url,
    this.faviconHash,
  });

  final String url;
  final String? faviconHash;

  @override
  String get label => title.trim().isEmpty ? url : title.trim();
}

final class BookmarkFolder extends BookmarkNode {
  const BookmarkFolder({
    required super.id,
    required super.title,
    required this.children,
  });

  final List<BookmarkNode> children;

  bool get isRoot => id == kBookmarkRootId;

  @override
  String get label => title.trim().isEmpty ? 'Untitled folder' : title.trim();

  /// The pages directly in this folder, which is what "Open All" opens.
  List<BookmarkLink> get links => children.whereType<BookmarkLink>().toList();
}

/// A folder and how deep it is, for a list of them all.
class BookmarkFolderEntry {
  const BookmarkFolderEntry(this.folder, this.depth);

  final BookmarkFolder folder;
  final int depth;
}

/// The bookmarks at one moment. It does not change; the store makes another.
class BookmarkTree {
  BookmarkTree(this.root) {
    _index(root);
  }

  static final BookmarkTree empty = BookmarkTree(
    const BookmarkFolder(id: kBookmarkRootId, title: _rootTitle, children: []),
  );

  static const String _rootTitle = 'Bookmarks Bar';

  final BookmarkFolder root;
  final Map<String, BookmarkNode> _nodes = {};
  final Map<String, BookmarkFolder> _parents = {};

  void _index(BookmarkFolder folder) {
    _nodes[folder.id] = folder;
    for (final child in folder.children) {
      _nodes[child.id] = child;
      _parents[child.id] = folder;
      if (child is BookmarkFolder) _index(child);
    }
  }

  BookmarkNode? node(String id) => _nodes[id];

  BookmarkFolder? folder(String id) {
    final found = _nodes[id];
    return found is BookmarkFolder ? found : null;
  }

  BookmarkFolder? parentOf(String id) => _parents[id];

  /// The folders from the root down to the one holding [id], without it.
  List<BookmarkFolder> pathTo(String id) {
    final path = <BookmarkFolder>[];
    for (var at = _parents[id]; at != null; at = _parents[at.id]) {
      path.insert(0, at);
    }
    return path;
  }

  /// Whether [folderId] is [id] or somewhere inside it.
  bool contains(String id, String folderId) {
    if (id == folderId) return true;
    return pathTo(folderId).any((folder) => folder.id == id);
  }

  /// Whether [id] can be put in the folder [folderId]: nothing goes into
  /// itself, and the root goes nowhere.
  bool canMove(String id, String folderId) =>
      id != kBookmarkRootId &&
      _nodes.containsKey(id) &&
      folder(folderId) != null &&
      !contains(id, folderId);

  /// What comes after [id] in [folderId], passing over [skipping]. Null where
  /// nothing does, which is the end of the folder.
  String? idAfter(String folderId, String id, {String? skipping}) {
    final children = folder(folderId)?.children ?? const <BookmarkNode>[];
    var seen = false;
    for (final child in children) {
      if (child.id == id) {
        seen = true;
      } else if (seen && child.id != skipping) {
        return child.id;
      }
    }
    return null;
  }

  /// Every page, folders flattened in the order they are written in.
  Iterable<BookmarkLink> get links => linksIn(root);

  /// Every page in [folder] and the folders inside it.
  Iterable<BookmarkLink> linksIn(BookmarkFolder folder) sync* {
    for (final child in folder.children) {
      switch (child) {
        case BookmarkLink():
          yield child;
        case BookmarkFolder():
          yield* linksIn(child);
      }
    }
  }

  BookmarkLink? linkFor(String url) {
    for (final link in links) {
      if (link.url == url) return link;
    }
    return null;
  }

  /// Every folder, the root first, in the order they are written in. What is
  /// in [without], and that folder itself, is left out.
  List<BookmarkFolderEntry> folders({String? without}) {
    final found = <BookmarkFolderEntry>[];
    void collect(BookmarkFolder folder, int depth) {
      if (without != null && folder.id == without) return;
      found.add(BookmarkFolderEntry(folder, depth));
      for (final child in folder.children.whereType<BookmarkFolder>()) {
        collect(child, depth + 1);
      }
    }

    collect(root, 0);
    return found;
  }

  /// Pages and folders whose title or address holds [query].
  List<BookmarkNode> search(String query) {
    final wanted = query.trim().toLowerCase();
    if (wanted.isEmpty) return const [];
    final found = <BookmarkNode>[];
    void collect(BookmarkFolder folder) {
      for (final child in folder.children) {
        final matches =
            child.title.toLowerCase().contains(wanted) ||
            (child is BookmarkLink && child.url.toLowerCase().contains(wanted));
        if (matches) found.add(child);
        if (child is BookmarkFolder) collect(child);
      }
    }

    collect(root);
    return found;
  }
}

/// The browser's bookmarks, owned by the UI.
///
/// Bookmarks are a feature of the browser's UI, not of the engine: Ladybird
/// keeps its own store in its Qt frontend, and nothing in the engine reads
/// them. The engine only lends the profile directory they live in and the
/// favicon PNGs they point at by hash.
///
/// The file format is the one Ladybird's own frontend writes, so an existing
/// Bookmarks.json keeps working:
///
///     {"version": 2, "items": [{"type": "bookmark", ...}, {"type": "folder", ...}]}
///
/// The items are kept as they were read and edited in place, so that what this
/// does not know about them is written back.
class BookmarkStore {
  static const int _version = 2;
  static const String _fileName = 'Bookmarks.json';

  List<dynamic> _items = [];
  Map<String, dynamic> _document = {};
  String? _filePath;

  /// Whether writing would lose what is on disk and could not be read.
  bool _readOnly = false;

  BookmarkTree? _tree;
  String? Function(String faviconHash)? _faviconPng;
  final Map<String, String?> _faviconCache = {};
  final List<void Function()> _listeners = [];

  void addListener(void Function() listener) => _listeners.add(listener);

  void removeListener(void Function() listener) => _listeners.remove(listener);

  /// Reads the profile's bookmarks, once there is a [directory] to read them
  /// from. [faviconPng] looks up what [favicon] answers.
  void open({
    required String? directory,
    String? Function(String faviconHash)? faviconPng,
  }) {
    _faviconPng ??= faviconPng;
    if (_filePath != null || directory == null) return;
    _filePath = '$directory/$_fileName';
    _load(File(_filePath!));
    _tree = null;
    _notify();
  }

  BookmarkTree get tree => _tree ??= BookmarkTree(
    BookmarkFolder(
      id: kBookmarkRootId,
      title: BookmarkTree._rootTitle,
      children: _nodesOf(_items),
    ),
  );

  /// The base64 PNG of a favicon, or null when there is none.
  String? favicon(String? hash) {
    final read = _faviconPng;
    if (hash == null || hash.isEmpty || read == null) return null;
    return _faviconCache.putIfAbsent(hash, () => read(hash));
  }

  /// The bookmarks to show in a flat list, folders flattened in document order.
  List<BirdBookmark> bookmarks({
    required String? directory,
    String? Function(String faviconHash)? faviconPng,
  }) {
    open(directory: directory, faviconPng: faviconPng);
    return flat();
  }

  List<BirdBookmark> flat() => [
    for (final link in tree.links)
      BirdBookmark(
        url: link.url,
        title: link.label,
        favicon: favicon(link.faviconHash),
      ),
  ];

  /// Adds the page as a bookmark, or removes it when it is already one.
  void toggle({
    required String? directory,
    required String url,
    required String title,
    String? faviconHash,
  }) {
    open(directory: directory);

    final normalizedUrl = url.trim();
    if (normalizedUrl.isEmpty) return;

    final existing = tree.linkFor(normalizedUrl);
    if (existing != null) {
      remove(existing.id);
    } else {
      addLink(url: normalizedUrl, title: title, faviconHash: faviconHash);
    }
  }

  /// Adds a page to [folderId], before [beforeId] or at the end. Returns its
  /// id, or null when there is no such folder or no address.
  String? addLink({
    required String url,
    String title = '',
    String? faviconHash,
    String folderId = kBookmarkRootId,
    String? beforeId,
  }) {
    if (url.trim().isEmpty) return null;
    return _add(folderId, beforeId, {
      'type': 'bookmark',
      'url': url.trim(),
      if (title.trim().isNotEmpty) 'title': title.trim(),
      'faviconHash': ?faviconHash,
    });
  }

  String? addFolder({
    required String title,
    String folderId = kBookmarkRootId,
    String? beforeId,
  }) => _add(folderId, beforeId, {
    'type': 'folder',
    if (title.trim().isNotEmpty) 'title': title.trim(),
    'children': <dynamic>[],
  });

  /// Renames a page or a folder, or points a page elsewhere.
  bool update(String id, {String? title, String? url}) {
    final found = _find(_items, id);
    if (found == null) return false;
    final item = found.item;
    var changed = false;

    if (title != null) {
      final next = title.trim();
      if (next != (item['title'] ?? '')) {
        next.isEmpty ? item.remove('title') : item['title'] = next;
        changed = true;
      }
    }
    final nextUrl = url?.trim();
    if (nextUrl != null &&
        nextUrl.isNotEmpty &&
        item['type'] == 'bookmark' &&
        nextUrl != item['url']) {
      item['url'] = nextUrl;
      // It was the old page's.
      item.remove('faviconHash');
      changed = true;
    }
    if (!changed) return false;

    item['lastModified'] = _now();
    _changed();
    return true;
  }

  /// Puts [id] in [folderId], before [beforeId] or at the end. False when that
  /// is where it already is, or it cannot go there.
  bool move(String id, {required String folderId, String? beforeId}) {
    if (id == beforeId || !tree.canMove(id, folderId)) return false;
    final source = _find(_items, id);
    final target = _childrenOf(folderId);
    if (source == null || target == null) return false;

    final from = source.siblings.indexOf(source.item);
    source.siblings.removeAt(from);
    final to = _indexBefore(target, beforeId);
    target.insert(to, source.item);
    if (identical(target, source.siblings) && to == from) return false;

    _changed();
    return true;
  }

  /// Removes a page, or a folder with everything in it.
  bool remove(String id) {
    final found = _find(_items, id);
    if (found == null) return false;
    found.siblings.remove(found.item);
    _changed();
    return true;
  }

  /// Orders a folder's contents by name, folders first.
  void sortByName(String folderId) {
    final children = _childrenOf(folderId);
    if (children == null) return;
    String key(dynamic item) {
      if (item is! Map) return '';
      final title = item['title'];
      final url = item['url'];
      final name = title is String && title.trim().isNotEmpty ? title : url;
      return name is String ? name.toLowerCase() : '';
    }

    int rank(dynamic item) => item is Map && item['type'] == 'folder' ? 0 : 1;
    children.sort((a, b) {
      final byKind = rank(a).compareTo(rank(b));
      return byKind != 0 ? byKind : key(a).compareTo(key(b));
    });
    _changed();
  }

  String? _add(String folderId, String? beforeId, Map<String, dynamic> fields) {
    final children = _childrenOf(folderId);
    if (children == null) return null;
    final id = _generateId();
    final now = _now();
    children.insert(_indexBefore(children, beforeId), <String, dynamic>{
      'id': id,
      'dateAdded': now,
      'lastModified': now,
      ...fields,
    });
    _changed();
    return id;
  }

  int _indexBefore(List<dynamic> items, String? beforeId) {
    if (beforeId == null) return items.length;
    final at = items.indexWhere(
      (item) => item is Map && item['id'] == beforeId,
    );
    return at < 0 ? items.length : at;
  }

  List<dynamic>? _childrenOf(String folderId) {
    if (folderId == kBookmarkRootId) return _items;
    final item = _find(_items, folderId)?.item;
    if (item == null || item['type'] != 'folder') return null;
    final children = item['children'];
    if (children is List) return children;
    return item['children'] = <dynamic>[];
  }

  ({Map<dynamic, dynamic> item, List<dynamic> siblings})? _find(
    List<dynamic> items,
    String id,
  ) {
    for (final item in items) {
      if (item is! Map) continue;
      if (item['id'] == id) return (item: item, siblings: items);
      final children = item['children'];
      if (item['type'] == 'folder' && children is List) {
        final found = _find(children, id);
        if (found != null) return found;
      }
    }
    return null;
  }

  List<BookmarkNode> _nodesOf(List<dynamic> items) {
    final nodes = <BookmarkNode>[];
    for (final item in items) {
      if (item is! Map) continue;
      final id = item['id'] as Object?;
      final title = item['title'];
      if (id is! String) continue;

      if (item['type'] == 'bookmark') {
        final url = item['url'];
        if (url is! String || url.trim().isEmpty) continue;
        final hash = item['faviconHash'];
        nodes.add(
          BookmarkLink(
            id: id,
            title: title is String ? title : '',
            url: url,
            faviconHash: hash is String ? hash : null,
          ),
        );
      } else if (item['type'] == 'folder') {
        final children = item['children'];
        nodes.add(
          BookmarkFolder(
            id: id,
            title: title is String ? title : '',
            children: children is List ? _nodesOf(children) : const [],
          ),
        );
      }
    }
    return nodes;
  }

  // Every item needs an id of its own to be moved or edited by.
  void _identify(List<dynamic> items, Set<String> taken) {
    for (final item in items) {
      if (item is! Map) continue;
      final id = item['id'];
      if (id is! String || id.isEmpty || !taken.add(id)) {
        final fresh = _generateId();
        item['id'] = fresh;
        taken.add(fresh);
      }
      final children = item['children'];
      if (children is List) _identify(children, taken);
    }
  }

  void _load(File file) {
    // What was added before there was a file to read is not kept: nothing
    // reaches the store before the engine has a profile.
    _items = [];
    _document = {};
    _readOnly = false;

    final String contents;
    try {
      if (!file.existsSync()) {
        _items = _defaultItems();
        _save();
        return;
      }
      contents = file.readAsStringSync();
    } on FileSystemException catch (error) {
      _log('Unable to read bookmarks: $error');
      _readOnly = true;
      return;
    }

    try {
      final decoded = jsonDecode(contents);
      if (decoded is Map && decoded['items'] is List) {
        _document = Map<String, dynamic>.from(decoded);
        _items = List<dynamic>.from(decoded['items'] as List);
        _identify(_items, {});
        return;
      }
      _log('Bookmarks file has no list of items.');
    } on FormatException catch (error) {
      _log('Unable to parse bookmarks: $error');
    }
    _setAside(file);
  }

  // A file that cannot be understood is kept beside the one that replaces it.
  void _setAside(File file) {
    try {
      file.copySync('${file.path}.unreadable-${_now()}');
    } on FileSystemException catch (error) {
      _log('Unable to keep the unreadable bookmarks: $error');
      _readOnly = true;
    }
  }

  void _changed() {
    _tree = null;
    _save();
    _notify();
  }

  void _notify() {
    for (final listener in List.of(_listeners)) {
      listener();
    }
  }

  void _save() {
    final path = _filePath;
    if (path == null || _readOnly) return;

    try {
      final file = File(path);
      file.parent.createSync(recursive: true);

      final temporary = File('$path.tmp');
      temporary.writeAsStringSync(
        jsonEncode({..._document, 'version': _version, 'items': _items}),
        flush: true,
      );
      temporary.renameSync(path);
    } on FileSystemException catch (error) {
      _log('Unable to write bookmarks: $error');
    }
  }

  void _log(String message) => stderr.writeln(message);

  // What a fresh profile starts with, matching what Ladybird's store seeds.
  List<dynamic> _defaultItems() {
    final now = _now();

    Map<String, dynamic> bookmark(String url, String title) => {
      'id': _generateId(),
      'type': 'bookmark',
      'dateAdded': now,
      'lastModified': now,
      'url': url,
      'title': title,
    };

    return [
      bookmark('https://ladybird.org/', 'Ladybird'),
      bookmark(
        'https://github.com/LadybirdBrowser/ladybird',
        'Ladybird GitHub',
      ),
      bookmark('https://discord.com/invite/nvfjVJ4Svh', 'Ladybird Discord'),
    ];
  }

  static int _now() => DateTime.now().millisecondsSinceEpoch;

  static final Random _random = Random.secure();

  static String _generateId() {
    final bytes = List<int>.generate(16, (_) => _random.nextInt(256));

    // RFC 4122 version 4.
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;

    final hex = bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0'));
    return '${hex.take(4).join()}-${hex.skip(4).take(2).join()}-'
        '${hex.skip(6).take(2).join()}-${hex.skip(8).take(2).join()}-'
        '${hex.skip(10).take(6).join()}';
  }
}
