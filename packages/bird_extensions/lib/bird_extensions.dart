/// Finding extensions on addons.mozilla.org.
///
/// Ladybird installs, loads and runs WebExtensions itself, and installs them
/// from a packed file. This is the part that gets the file: it looks an
/// add-on up on AMO and downloads it, checked against the hash AMO publishes.
library;

export 'src/amo_client.dart';
export 'src/http_fetcher.dart';
