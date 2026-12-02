/// Asks for the bookmark of a tab's page to be made and shown for editing, as
/// Command+D does. Whatever shows that tab's address answers.
class BookmarkEditRequests {
  BookmarkEditRequests._();

  static final BookmarkEditRequests instance = BookmarkEditRequests._();

  final List<bool Function(int viewId)> _handlers = [];

  void addHandler(bool Function(int viewId) handler) => _handlers.add(handler);

  void removeHandler(bool Function(int viewId) handler) =>
      _handlers.remove(handler);

  /// False when nothing on screen can show it, such as in fullscreen.
  bool request(int viewId) =>
      List.of(_handlers).any((handler) => handler(viewId));
}
