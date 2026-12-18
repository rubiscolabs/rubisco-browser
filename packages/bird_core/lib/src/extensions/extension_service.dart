import 'dart:async';
import 'dart:io';

import 'package:bird_extensions/bird_extensions.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ladybird/ladybird.dart';

/// What the app does with extensions. The engine runs them: it installs and
/// loads them, gives them tabs, and keeps their toolbar buttons, so this is
/// what the app asks of it and what it fetches for it. Extensions come from
/// addons.mozilla.org or from a file.
class ExtensionService {
  ExtensionService({LadybirdExtensions? engine, AmoClient? amo})
    : engine = engine ?? LadybirdExtensions.instance {
    _fetcher = IoHttpFetcher(userAgent: 'Rubisco');
    _amo = amo ?? AmoClient(_fetcher);
    this.engine.start();
    // What is installed changes as the engine installs, enables and loads, and
    // it tells of each of those with the buttons.
    _subscriptions.add(this.engine.actions.listen((_) => _changed.add(null)));
    _subscriptions.add(this.engine.notices.listen((_) => _changed.add(null)));
  }

  final LadybirdExtensions engine;
  late final IoHttpFetcher _fetcher;
  late final AmoClient _amo;
  final List<StreamSubscription<Object?>> _subscriptions = [];
  final StreamController<void> _changed = StreamController<void>.broadcast();
  final List<Directory> _downloads = [];

  /// Fires when what is installed may have changed.
  Stream<void> get installedChanges => _changed.stream;

  List<InstalledExtensionInfo> installed() => engine.installed();

  /// The toolbar buttons.
  List<ExtensionAction> get actions => engine.currentActions;

  /// Downloads an extension from addons.mozilla.org, which the engine then
  /// asks the user about. [input] is a link or the name in one. Returns the
  /// name of the extension, once the engine has the file.
  Future<String> installFromAmo(
    String input, {
    void Function(int received, int? total)? onProgress,
  }) async {
    final addon = await _amo.lookup(input);
    if (addon.type != 'extension') {
      throw AmoException('${addon.name} is a ${addon.type}, not an extension');
    }
    if (addon.requiresPayment) {
      throw AmoException('${addon.name} has to be paid for');
    }
    final bytes = await _amo.download(addon, onProgress: onProgress);

    await _forgetDownloads();
    final directory = await Directory.systemTemp.createTemp('rubisco-addon');
    _downloads.add(directory);
    final file = File('${directory.path}/${addon.slug}-${addon.version}.xpi');
    await file.writeAsBytes(bytes, flush: true);
    engine.installFromFile(file.path);
    return addon.name;
  }

  /// Installs from a packed file, which the engine asks the user about.
  void installFromFile(String path) => engine.installFromFile(path);

  void setEnabled(String id, {required bool enabled}) {
    engine.setEnabled(id, enabled: enabled);
    _changed.add(null);
  }

  void remove(String id) {
    engine.remove(id);
    _changed.add(null);
  }

  String? setPinned(String id, {required bool pinned}) =>
      engine.setPinned(id, pinned: pinned);

  String? setPrivateBrowsingAllowed(String id, {required bool allowed}) {
    final error = engine.setPrivateBrowsingAllowed(id, allowed: allowed);
    _changed.add(null);
    return error;
  }

  Future<void> _forgetDownloads() async {
    for (final directory in _downloads) {
      try {
        await directory.delete(recursive: true);
      } on FileSystemException {
        // It is only a temporary file.
      }
    }
    _downloads.clear();
  }

  Future<void> dispose() async {
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    engine.stop();
    await _changed.close();
    await _forgetDownloads();
    _fetcher.close();
  }
}

/// The extensions of this app. The engine is up by the time anything asks.
final extensionServiceProvider = Provider<ExtensionService>((ref) {
  final service = ExtensionService();
  ref.onDispose(() => unawaited(service.dispose()));
  return service;
});

/// What is installed, kept current as it changes.
final installedExtensionsProvider =
    StreamProvider<List<InstalledExtensionInfo>>((ref) async* {
      final service = ref.watch(extensionServiceProvider);
      yield service.installed();
      await for (final _ in service.installedChanges) {
        yield service.installed();
      }
    });

/// The toolbar buttons of the extensions that are loaded, kept current as they
/// change.
final extensionActionsProvider = StreamProvider<List<ExtensionAction>>((
  ref,
) async* {
  final service = ref.watch(extensionServiceProvider);
  yield service.actions;
  yield* service.engine.actions;
});
