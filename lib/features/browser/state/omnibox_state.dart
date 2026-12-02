import 'dart:convert';

import 'package:bird_core/bird_core.dart';
import 'package:ladybird/ladybird.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

part 'omnibox_state.g.dart';

enum OmniboxSuggestionType {
  bookmark,
  history,
  searchQuery,
  searchAction,

  /// An address itself: what was typed, or what it was completed to.
  address,
}

class OmniboxSuggestion {
  final OmniboxSuggestionType type;
  final String title;
  final String value;
  final String? subtitle;
  final String? favicon;

  const OmniboxSuggestion({
    required this.type,
    required this.title,
    required this.value,
    this.subtitle,
    this.favicon,
  });

  /// Whether [value] is words to search for rather than an address.
  bool get isSearch =>
      type == OmniboxSuggestionType.searchAction ||
      type == OmniboxSuggestionType.searchQuery;
}

/// What the desktop address bar offers for what has been typed. The first row
/// is what Enter takes, and [completion] is what the field fills in for it.
class OmniboxProposal {
  const OmniboxProposal(this.rows, this.completion);

  final List<OmniboxSuggestion> rows;
  final InlineCompletion? completion;
}

class BrowserOmniboxState {
  /// Every bookmarked page, folders flattened.
  final List<BirdBookmark> bookmarks;
  final BookmarkTree? _bookmarkTree;
  final List<OmniboxSuggestion> historySuggestions;

  const BrowserOmniboxState({
    this.bookmarks = const [],
    BookmarkTree? bookmarkTree,
    this.historySuggestions = const [],
  }) : _bookmarkTree = bookmarkTree;

  BookmarkTree get bookmarkTree => _bookmarkTree ?? BookmarkTree.empty;

  BrowserOmniboxState copyWith({
    List<BirdBookmark>? bookmarks,
    BookmarkTree? bookmarkTree,
    List<OmniboxSuggestion>? historySuggestions,
  }) {
    return BrowserOmniboxState(
      bookmarks: bookmarks ?? this.bookmarks,
      bookmarkTree: bookmarkTree ?? _bookmarkTree,
      historySuggestions: historySuggestions ?? this.historySuggestions,
    );
  }
}

@Riverpod(keepAlive: true)
class BrowserOmnibox extends _$BrowserOmnibox {
  @override
  BrowserOmniboxState build() {
    // Whatever changes the bookmarks, in whichever window, every one shows it.
    final store = ref.watch(bookmarkStoreProvider);
    void changed() => state = state.copyWith(
      bookmarks: store.flat(),
      bookmarkTree: store.tree,
    );
    store.addListener(changed);
    ref.onDispose(() => store.removeListener(changed));
    return const BrowserOmniboxState();
  }

  String searchEngineLabel(LadybirdController controller) =>
      controller.activeSearchEngine.name;

  bool isDefaultSearchHome(LadybirdController controller, String inputUrl) {
    final value = inputUrl.trim();
    if (value.isEmpty) return false;

    final parsed = Uri.tryParse(value);
    if (parsed == null || !parsed.hasScheme) return false;

    final searchEngineHost = Uri.tryParse(
      controller.activeSearchEngine.queryUrl,
    )?.host.toLowerCase();
    if (searchEngineHost == null || searchEngineHost.isEmpty) return false;

    final host = parsed.host.toLowerCase();
    final isDefaultHost =
        host == searchEngineHost || host == 'www.$searchEngineHost';
    if (!isDefaultHost) return false;

    // Search engine home pages redirect to the same root URL with tracking or
    // cache-busting parameters (Google appends "?zx=..."). Those are still the
    // untouched new-tab page, not a destination the omnibox should reveal.
    return parsed.path.isEmpty || parsed.path == '/';
  }

  // True while [url] is still a new tab's untouched page: the initial
  // about:blank document, the new tab page, or, where a new tab starts at the
  // search engine, its home page (including a redirect that adds query
  // parameters).
  bool isUntouchedNewTabUrl(LadybirdController controller, String url) {
    final value = url.trim();
    if (value.isEmpty || value == 'about:blank' || value == kNewTabUrl) {
      return true;
    }
    return isDefaultSearchHome(controller, value);
  }

  String normalizeUrl(String input) {
    final value = input.trim();
    if (value.isEmpty) return '';

    final parsed = Uri.tryParse(value);
    if (parsed == null) return value;
    if (parsed.hasScheme) return parsed.toString();
    return 'https://$value';
  }

  bool isLikelyUrl(String input) {
    final value = input.trim();
    if (value.isEmpty) return false;

    final parsed = Uri.tryParse(value);
    if (parsed != null && parsed.hasScheme) return true;

    return value.contains('.') && !value.contains(' ');
  }

  String buildNavigationTarget(LadybirdController controller, String input) {
    final value = input.trim();
    if (value.isEmpty) return '';

    if (isLikelyUrl(value)) {
      return normalizeUrl(value);
    }

    final engine = controller.activeSearchEngine;
    return engine.queryUrl.replaceAll('%s', Uri.encodeQueryComponent(value));
  }

  bool isBookmarked(String url) {
    if (url.trim().isEmpty) return false;
    final normalized = normalizeUrl(url);
    return state.bookmarks.any((bookmark) => bookmark.url == normalized);
  }

  void refreshBookmarks(LadybirdController controller) {
    final store = ref.read(bookmarkStoreProvider);
    final bookmarks = store.bookmarks(
      directory: controller.getProfileConfigDirectory(),
      faviconPng: controller.getFaviconPngBase64,
    );
    state = state.copyWith(bookmarks: bookmarks, bookmarkTree: store.tree);
  }

  void refreshHistorySuggestionsFromEngine(
    LadybirdController controller,
    String query,
  ) {
    final rawJson = controller.getHistoryAutocompleteJson(query, limit: 8);
    final historySuggestions = _parseHistorySuggestionsJson(rawJson);
    state = state.copyWith(historySuggestions: historySuggestions);
  }

  /// The bookmark of the page [controller] shows, if it has one.
  BookmarkLink? bookmarkFor(LadybirdController controller) =>
      state.bookmarkTree.linkFor(normalizeUrl(controller.urlNotifier.value));

  /// Bookmarks the page [controller] shows in [folderId], and returns the new
  /// bookmark's id.
  String? addBookmarkForView(
    LadybirdController controller, {
    String folderId = kBookmarkRootId,
  }) {
    refreshBookmarks(controller);
    final url = normalizeUrl(controller.urlNotifier.value);
    if (url.isEmpty) return null;
    final store = ref.read(bookmarkStoreProvider);
    return store.addLink(
      url: url,
      title: controller.titleNotifier.value,
      faviconHash: controller.getViewFaviconHash(),
      // The folder may have gone since it was last used.
      folderId: store.tree.folder(folderId) == null
          ? kBookmarkRootId
          : folderId,
    );
  }

  void toggleBookmarkForCurrentView(LadybirdController controller) {
    refreshBookmarks(controller);
    ref
        .read(bookmarkStoreProvider)
        .toggle(
          directory: controller.getProfileConfigDirectory(),
          url: controller.urlNotifier.value,
          title: controller.titleNotifier.value,
          faviconHash: controller.getViewFaviconHash(),
        );
    refreshBookmarks(controller);
  }

  String? _readFavicon(Map<String, dynamic> item) {
    final candidates = [
      item['favicon'],
      item['favicon_base64_png'],
      item['icon'],
      item['icon_url'],
    ];

    for (final candidate in candidates) {
      if (candidate is String && candidate.trim().isNotEmpty) {
        return candidate.trim();
      }
    }

    return null;
  }

  List<OmniboxSuggestion> _parseHistorySuggestionsJson(String rawJson) {
    if (rawJson.trim().isEmpty) return const [];

    final decoded = jsonDecode(rawJson);
    if (decoded is! List<dynamic>) return const [];

    final items = <OmniboxSuggestion>[];
    for (final entry in decoded) {
      if (entry is! Map<String, dynamic>) continue;
      final rawUrl = entry['url'];
      if (rawUrl is! String || rawUrl.trim().isEmpty) continue;

      final rawTitle = entry['title'];
      final title = (rawTitle is String && rawTitle.trim().isNotEmpty)
          ? rawTitle.trim()
          : rawUrl;

      items.add(
        OmniboxSuggestion(
          type: OmniboxSuggestionType.history,
          title: title,
          value: rawUrl,
          subtitle: rawUrl,
          favicon: _readFavicon(entry),
        ),
      );
    }

    return items;
  }

  Iterable<OmniboxSuggestion> suggestionsFor(
    LadybirdController controller,
    String input,
  ) {
    final query = input.trim();
    final queryLower = query.toLowerCase();

    final items = <OmniboxSuggestion>[];

    if (query.isNotEmpty && !isLikelyUrl(query)) {
      items.add(
        OmniboxSuggestion(
          type: OmniboxSuggestionType.searchAction,
          title: 'Search ${searchEngineLabel(controller)} for "$query"',
          value: query,
          subtitle: 'Search suggestion',
        ),
      );
    }

    for (final bookmark in state.bookmarks) {
      if (query.isNotEmpty &&
          !bookmark.title.toLowerCase().contains(queryLower) &&
          !bookmark.url.toLowerCase().contains(queryLower)) {
        continue;
      }

      items.add(
        OmniboxSuggestion(
          type: OmniboxSuggestionType.bookmark,
          title: bookmark.title,
          value: bookmark.url,
          subtitle: bookmark.url,
          favicon: bookmark.favicon,
        ),
      );
    }

    for (final suggestion in state.historySuggestions) {
      if (query.isNotEmpty &&
          !suggestion.title.toLowerCase().contains(queryLower) &&
          !suggestion.value.toLowerCase().contains(queryLower)) {
        continue;
      }
      items.add(suggestion);
    }

    final deduped = <String>{};
    final limited = <OmniboxSuggestion>[];

    for (final item in items) {
      final key = '${item.type}:${item.value}';
      if (deduped.add(key)) {
        limited.add(item);
      }
      if (limited.length >= 8) break;
    }

    return limited;
  }

  static const int _maxRows = 8;
  static const int _maxRemoteRows = 4;

  /// The rows for [typed], led by the one Enter would take: an address that
  /// completes it if [complete] allows one and one does, else what was typed,
  /// as an address or as a search.
  OmniboxProposal propose(
    LadybirdController controller,
    String typed, {
    required bool complete,
    List<OmniboxSuggestion> remote = const [],
  }) {
    final query = typed.trim();
    if (query.isEmpty) return const OmniboxProposal([], null);
    final lower = query.toLowerCase();

    // Both come best first; history, which the engine ranks, leads.
    final candidates = [
      ..._parseHistorySuggestionsJson(
        controller.getHistoryAutocompleteJson(query, limit: _maxRows),
      ),
      for (final bookmark in state.bookmarks)
        if (bookmark.title.toLowerCase().contains(lower) ||
            bookmark.url.toLowerCase().contains(lower))
          OmniboxSuggestion(
            type: OmniboxSuggestionType.bookmark,
            title: bookmark.title,
            value: bookmark.url,
            favicon: bookmark.favicon,
          ),
    ];
    final arranged = arrangeSuggestions(
      typed,
      candidates,
      urlOf: (candidate) => candidate.value,
      complete: complete,
    );

    final search = OmniboxSuggestion(
      type: OmniboxSuggestionType.searchAction,
      title: query,
      value: query,
      subtitle: '${searchEngineLabel(controller)} Search',
    );
    OmniboxSuggestion address(String url) => OmniboxSuggestion(
      type: OmniboxSuggestionType.address,
      title: '',
      value: url,
    );

    final completion = arranged.completion;
    final others = [...arranged.candidates];
    final OmniboxSuggestion lead;
    if (completion != null) {
      // Filling in only a site's name goes to the site, which need not be the
      // page that suggested it. The first row is always where Enter goes.
      lead = others.first.value == completion.target
          ? others.removeAt(0)
          : address(completion.target);
    } else {
      lead = isLikelyUrl(query) ? address(normalizeUrl(query)) : search;
    }

    final local = [
      lead,
      if (!identical(lead, search)) search,
      ...others.where((other) => other.value != lead.value),
    ];
    // What the search engine suggests goes after what is known here, and some
    // of the rows are kept for it, so that a long history does not hide it.
    final known = {for (final row in local) row.value.toLowerCase()};
    final suggested = [
      for (final row in remote)
        if (known.add(row.value.toLowerCase())) row,
    ].take(_maxRemoteRows).toList(growable: false);
    return OmniboxProposal([
      ...local.take(_maxRows - suggested.length),
      ...suggested,
    ], completion);
  }

  /// The rows for what the search engine suggested for [typed]: the words to
  /// search for, and the addresses it knows of.
  static List<OmniboxSuggestion> remoteRows(
    List<LadybirdSuggestion> suggestions,
    String typed,
  ) {
    final typedLower = typed.trim().toLowerCase();
    return [
      for (final suggestion in suggestions)
        if (suggestion.isRemote &&
            !suggestion.isVerbatim &&
            suggestion.text.toLowerCase() != typedLower)
          suggestion.source == 'remoteUrl'
              ? OmniboxSuggestion(
                  type: OmniboxSuggestionType.address,
                  title: '',
                  value: suggestion.text,
                )
              : OmniboxSuggestion(
                  type: OmniboxSuggestionType.searchQuery,
                  title: suggestion.display,
                  value: suggestion.text,
                ),
    ];
  }

  /// What is kept of the rows from before the text changed, until the search
  /// engine has answered for the new text: those that still fit it.
  static List<OmniboxSuggestion> remoteRowsStillFitting(
    List<OmniboxSuggestion> rows,
    String typed,
  ) {
    final text = typed.trim().toLowerCase();
    return [
      for (final row in rows)
        if (row.value.toLowerCase().startsWith(text)) row,
    ];
  }
}
