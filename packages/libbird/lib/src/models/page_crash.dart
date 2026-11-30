/// A page whose process crashed. Each crash is a new one of these.
class PageCrash {
  PageCrash({required this.url, required this.exceededMemoryLimit});

  /// The address of the page that was lost.
  final String url;

  /// Whether the process was ended for the memory it used.
  final bool exceededMemoryLimit;
}
