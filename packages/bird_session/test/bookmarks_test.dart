import 'dart:convert';
import 'dart:io';

import 'package:bird_session/bird_session.dart';
import 'package:test/test.dart';

void main() {
  late Directory dir;
  late File file;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('bookmarks_test');
    file = File('${dir.path}/Bookmarks.json');
  });
  tearDown(() => dir.deleteSync(recursive: true));

  Map<String, Object?> link(String id, [String? title]) => {
    'id': id,
    'type': 'bookmark',
    'url': 'https://$id.example/',
    'title': ?title,
  };

  Map<String, Object?> folder(
    String id, [
    List<Object?> children = const [],
    String? title,
  ]) => {
    'id': id,
    'type': 'folder',
    'title': title ?? id,
    'children': children,
  };

  BookmarkStore write(List<Object?> items) {
    file.writeAsStringSync(jsonEncode({'version': 2, 'items': items}));
    return BookmarkStore()..open(directory: dir.path);
  }

  List<Object?> saved() =>
      (jsonDecode(file.readAsStringSync()) as Map)['items'] as List<Object?>;

  String shape(BookmarkFolder folder) => folder.children
      .map(
        (node) => switch (node) {
          BookmarkLink() => node.id,
          BookmarkFolder() => '${node.id}(${shape(node)})',
        },
      )
      .join(' ');

  String shapeOnDisk() =>
      shape((BookmarkStore()..open(directory: dir.path)).tree.root);

  test('an existing file loads, flattens and toggles', () {
    final store = write([
      folder('work', [
        {...link('a', 'Example'), 'faviconHash': 'h1'},
      ]),
      link('b'),
    ]);

    final flat = store.bookmarks(
      directory: dir.path,
      faviconPng: (hash) => hash == 'h1' ? 'YmFzZTY0' : null,
    );
    expect(flat.map((bookmark) => bookmark.url), [
      'https://a.example/',
      'https://b.example/',
    ]);
    expect(flat.first.title, 'Example');
    expect(flat.first.favicon, 'YmFzZTY0');
    expect(flat.last.title, 'https://b.example/');

    store.toggle(
      directory: dir.path,
      url: 'https://third.example/',
      title: 'Third',
    );
    expect(store.tree.linkFor('https://third.example/'), isNotNull);
    store.toggle(directory: dir.path, url: 'https://a.example/', title: '');
    expect(shapeOnDisk(), startsWith('work() b '));
  });

  test('reading changes nothing, and what is not known is written back', () {
    final items = [
      {...link('a'), 'tags': 'x'},
      {'id': 's', 'type': 'separator'},
      folder('f'),
    ];
    final store = write(items);
    final before = file.readAsStringSync();
    expect(shape(store.tree.root), 'a f()');
    expect(file.readAsStringSync(), before);

    store.move('f', folderId: kBookmarkRootId, beforeId: 'a');
    expect(saved().map((item) => (item as Map)['id']), ['f', 'a', 's']);
    expect((saved()[1] as Map)['tags'], 'x');
  });

  test('items without ids of their own are given them', () {
    final store = write([
      {'type': 'bookmark', 'url': 'https://one.example/'},
      link('a'),
      link('a'),
    ]);
    final ids = store.tree.root.children.map((node) => node.id).toSet();
    expect(ids, hasLength(3));
  });

  test('reorders within a folder', () {
    final store = write([link('a'), link('b'), link('c')]);

    expect(store.move('c', folderId: kBookmarkRootId, beforeId: 'a'), isTrue);
    expect(shapeOnDisk(), 'c a b');
    expect(store.move('c', folderId: kBookmarkRootId), isTrue);
    expect(shapeOnDisk(), 'a b c');
    expect(
      store.move('a', folderId: kBookmarkRootId, beforeId: 'b'),
      isFalse,
      reason: 'it is there already',
    );
    expect(store.move('c', folderId: kBookmarkRootId), isFalse);
    expect(store.move('b', folderId: kBookmarkRootId, beforeId: 'b'), isFalse);
    expect(shapeOnDisk(), 'a b c');
  });

  test('moves into and out of nested folders, never into itself', () {
    final store = write([
      folder('f', [
        folder('g', [link('b')]),
      ]),
      link('a'),
    ]);

    expect(store.move('a', folderId: 'g', beforeId: 'b'), isTrue);
    expect(shapeOnDisk(), 'f(g(a b))');
    expect(store.move('b', folderId: kBookmarkRootId, beforeId: 'f'), isTrue);
    expect(shapeOnDisk(), 'b f(g(a))');

    expect(store.move('f', folderId: 'f'), isFalse);
    expect(store.move('f', folderId: 'g'), isFalse);
    expect(store.move('f', folderId: 'b'), isFalse);
    expect(store.move('missing', folderId: 'g'), isFalse);
    expect(shapeOnDisk(), 'b f(g(a))');

    expect(store.tree.pathTo('a').map((folder) => folder.id), ['', 'f', 'g']);
    expect(store.tree.canMove('f', 'g'), isFalse);
    expect(store.tree.canMove('g', ''), isTrue);
    expect(store.tree.folders().map((entry) => entry.depth), [0, 1, 2]);
    expect(store.tree.folders(without: 'g').map((entry) => entry.folder.id), [
      '',
      'f',
    ]);
  });

  test('says what comes after, passing over what is being moved', () {
    final tree = write([link('a'), link('b'), link('c')]).tree;
    expect(tree.idAfter('', 'a'), 'b');
    expect(tree.idAfter('', 'a', skipping: 'b'), 'c');
    expect(tree.idAfter('', 'c'), isNull);
  });

  test('creates, renames, edits, removes and tells of it', () {
    final store = write([
      {...link('a', 'A'), 'faviconHash': 'h'},
    ]);
    var changes = 0;
    store.addListener(() => changes++);
    final first = store.tree;

    final made = store.addFolder(title: 'New', beforeId: 'a')!;
    final nested = store.addLink(
      url: 'https://n.example/',
      title: 'N',
      folderId: made,
    )!;
    expect(shapeOnDisk(), '$made($nested) a');
    expect(store.tree, isNot(same(first)));

    expect(store.update(made, title: 'Renamed'), isTrue);
    expect(store.tree.folder(made)!.label, 'Renamed');
    expect(store.update(made, title: 'Renamed'), isFalse);

    expect(store.update('a', url: 'https://moved.example/'), isTrue);
    final moved = store.tree.node('a') as BookmarkLink;
    expect(moved.url, 'https://moved.example/');
    expect(moved.faviconHash, isNull);

    expect(store.remove(made), isTrue);
    expect(store.tree.node(nested), isNull);
    expect(shapeOnDisk(), 'a');
    expect(changes, 5);
  });

  test('sorts a folder by name, folders first', () {
    final store = write([
      link('1', 'beta'),
      folder('z', const [], 'Zed'),
      link('2', 'Alpha'),
    ]);
    store.sortByName(kBookmarkRootId);
    expect(shapeOnDisk(), 'z() 2 1');
  });

  test('searches titles and addresses through the folders', () {
    final tree = write([
      folder('f', [link('inner', 'Needle')], 'Hay'),
      link('needle'),
      link('other'),
    ]).tree;
    expect(tree.search('NEEDLE').map((node) => node.id), ['inner', 'needle']);
    expect(tree.search('hay').map((node) => node.id), ['f']);
    expect(tree.search('  '), isEmpty);
  });

  test('a fresh profile is seeded', () {
    final store = BookmarkStore()..open(directory: dir.path);
    expect(store.flat(), hasLength(3));
    expect(file.existsSync(), isTrue);
  });

  test('a file that cannot be read is kept, not written over', () {
    file.writeAsStringSync('{"version": 2, "items": [');
    final store = BookmarkStore()..open(directory: dir.path);
    expect(store.tree.root.children, isEmpty);
    store.addLink(url: 'https://new.example/');

    final kept = dir.listSync().whereType<File>().singleWhere(
      (entry) => entry.path.contains('.unreadable-'),
    );
    expect(kept.readAsStringSync(), '{"version": 2, "items": [');
    expect(saved(), hasLength(1));
  });

  test('nothing is read or written before there is a directory', () {
    final store = BookmarkStore()..open(directory: null);
    expect(store.tree.root.children, isEmpty);
    expect(file.existsSync(), isFalse);
    store.open(directory: dir.path);
    expect(store.tree.root.children, hasLength(3));
  });
}
