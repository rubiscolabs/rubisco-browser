import 'dart:async';
import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:ladybird/src/engine_library.dart';

/// A group of what an extension may do, under its heading.
class ExtensionPermissionGroup {
  const ExtensionPermissionGroup({required this.heading, required this.lines});

  factory ExtensionPermissionGroup.fromJson(Map<String, Object?> json) =>
      ExtensionPermissionGroup(
        heading: json['heading'] as String? ?? '',
        lines: [for (final line in json['lines'] as List? ?? []) '$line'],
      );

  final String heading;
  final List<String> lines;

  static List<ExtensionPermissionGroup> listFrom(Object? json) => [
    for (final group in json as List? ?? [])
      ExtensionPermissionGroup.fromJson((group as Map).cast()),
  ];
}

/// What the user is asked before an extension is installed or updated.
class ExtensionInstallPrompt {
  const ExtensionInstallPrompt({
    required this.requestId,
    required this.isUpdate,
    required this.title,
    required this.versionLine,
    required this.intro,
    required this.groups,
    required this.keptIntro,
    required this.keptGroups,
    required this.notice,
    required this.isSigned,
    required this.isReapproval,
    required this.replacesFolderCopy,
  });

  factory ExtensionInstallPrompt.fromJson(Map<String, Object?> json) =>
      ExtensionInstallPrompt(
        requestId: (json['requestId'] as num).toInt(),
        isUpdate: json['isUpdate'] as bool? ?? false,
        title: json['title'] as String? ?? '',
        versionLine: json['versionLine'] as String? ?? '',
        intro: json['intro'] as String? ?? '',
        groups: ExtensionPermissionGroup.listFrom(json['groups']),
        keptIntro: json['keptIntro'] as String?,
        keptGroups: ExtensionPermissionGroup.listFrom(json['keptGroups']),
        notice: json['notice'] as String? ?? '',
        isSigned: json['isSigned'] as bool? ?? false,
        isReapproval: json['isReapproval'] as bool? ?? false,
        replacesFolderCopy: json['replacesFolderCopy'] as bool? ?? false,
      );

  final int requestId;
  final bool isUpdate;
  final String title;
  final String versionLine;

  /// What comes before the groups, which are what the extension may do, or
  /// what an update adds.
  final String intro;
  final List<ExtensionPermissionGroup> groups;
  final String? keptIntro;
  final List<ExtensionPermissionGroup> keptGroups;
  final String notice;
  final bool isSigned;
  final bool isReapproval;

  /// Whether the extension replaces one with the same ID that was loaded from
  /// a folder, whose data is deleted.
  final bool replacesFolderCopy;
}

/// What the user is asked before an extension gets optional permissions.
class ExtensionPermissionPrompt {
  const ExtensionPermissionPrompt({
    required this.requestId,
    required this.title,
    required this.intro,
    required this.groups,
  });

  factory ExtensionPermissionPrompt.fromJson(Map<String, Object?> json) =>
      ExtensionPermissionPrompt(
        requestId: (json['requestId'] as num).toInt(),
        title: json['title'] as String? ?? '',
        intro: json['intro'] as String? ?? '',
        groups: ExtensionPermissionGroup.listFrom(json['groups']),
      );

  final int requestId;
  final String title;
  final String intro;
  final List<ExtensionPermissionGroup> groups;
}

/// An icon, as RGBA pixels.
class ExtensionIcon {
  const ExtensionIcon({
    required this.width,
    required this.height,
    required this.rgba,
  });

  static ExtensionIcon? fromJson(Object? json) {
    if (json is! Map) return null;
    final encoded = json['rgba'];
    if (encoded is! String) return null;
    return ExtensionIcon(
      width: (json['width'] as num).toInt(),
      height: (json['height'] as num).toInt(),
      rgba: base64Decode(encoded),
    );
  }

  final int width;
  final int height;
  final Uint8List rgba;
}

/// What a toolbar button shows.
class ExtensionActionState {
  const ExtensionActionState({
    required this.title,
    required this.badgeText,
    required this.badgeBackground,
    required this.badgeColor,
    required this.enabled,
    required this.icon,
  });

  factory ExtensionActionState.fromJson(Map<String, Object?> json) {
    List<int>? color(Object? value) =>
        value is List ? [for (final c in value) (c as num).toInt()] : null;
    return ExtensionActionState(
      title: json['title'] as String? ?? '',
      badgeText: json['badgeText'] as String? ?? '',
      badgeBackground: color(json['badgeBackground']),
      badgeColor: color(json['badgeColor']),
      enabled: json['enabled'] as bool? ?? true,
      icon: ExtensionIcon.fromJson(json['icon']),
    );
  }

  final String title;
  final String badgeText;

  /// Red, green, blue and alpha, if the extension set them.
  final List<int>? badgeBackground;
  final List<int>? badgeColor;
  final bool enabled;
  final ExtensionIcon? icon;
}

/// The toolbar button of an extension.
class ExtensionAction {
  const ExtensionAction({
    required this.extensionId,
    required this.name,
    required this.state,
    required this.tabs,
    required this.pinned,
    required this.isPageAction,
    required this.hasOptionsPage,
    required this.isSidebar,
    required this.runsInPrivateWindows,
  });

  factory ExtensionAction.fromJson(Map<String, Object?> json) {
    final tabs = <int, ExtensionActionState>{};
    for (final tab in json['tabs'] as List? ?? []) {
      final entry = (tab as Map).cast<String, Object?>();
      tabs[(entry['viewId'] as num).toInt()] = ExtensionActionState.fromJson(
        (entry['state'] as Map).cast(),
      );
    }
    return ExtensionAction(
      extensionId: json['extensionId'] as String,
      name: json['name'] as String? ?? '',
      state: ExtensionActionState.fromJson((json['state'] as Map).cast()),
      tabs: tabs,
      pinned: json['pinned'] as bool? ?? false,
      isPageAction: json['isPageAction'] as bool? ?? false,
      hasOptionsPage: json['hasOptionsPage'] as bool? ?? false,
      isSidebar: json['isSidebar'] as bool? ?? false,
      runsInPrivateWindows: json['runsInPrivateWindows'] as bool? ?? false,
    );
  }

  final String extensionId;
  final String name;

  /// What the button shows for any tab that is not one of [tabs].
  final ExtensionActionState state;
  final Map<int, ExtensionActionState> tabs;

  /// Whether the button shows in the toolbar, not only in the menu.
  final bool pinned;
  final bool isPageAction;
  final bool hasOptionsPage;
  final bool isSidebar;
  final bool runsInPrivateWindows;

  ExtensionActionState stateFor(int? viewId) =>
      viewId == null ? state : tabs[viewId] ?? state;
}

/// An extension the user installed.
class InstalledExtensionInfo {
  const InstalledExtensionInfo({
    required this.id,
    required this.name,
    required this.version,
    required this.enabled,
    required this.isLoaded,
    required this.loadError,
    required this.canReview,
    required this.isUpdatePending,
    required this.removed,
    required this.isRemovalPending,
    required this.privateBrowsingAllowed,
    required this.privateBrowsingRefused,
    required this.permissions,
  });

  factory InstalledExtensionInfo.fromJson(
    Map<String, Object?> json,
  ) => InstalledExtensionInfo(
    id: json['id'] as String,
    name: json['name'] as String? ?? '',
    version: json['version'] as String? ?? '',
    enabled: json['enabled'] as bool? ?? false,
    isLoaded: json['isLoaded'] as bool? ?? false,
    loadError: json['loadError'] as String?,
    canReview: json['canReview'] as bool? ?? false,
    isUpdatePending: json['isUpdatePending'] as bool? ?? false,
    removed: json['removed'] as bool? ?? false,
    isRemovalPending: json['isRemovalPending'] as bool? ?? false,
    privateBrowsingAllowed: json['privateBrowsingAllowed'] as bool? ?? false,
    privateBrowsingRefused: json['privateBrowsingRefused'] as bool? ?? false,
    permissions: ExtensionPermissionGroup.listFrom(json['permissions']),
  );

  final String id;
  final String name;
  final String version;
  final bool enabled;
  final bool isLoaded;
  final String? loadError;
  final bool canReview;
  final bool isUpdatePending;
  final bool removed;
  final bool isRemovalPending;
  final bool privateBrowsingAllowed;
  final bool privateBrowsingRefused;
  final List<ExtensionPermissionGroup> permissions;
}

/// What an extension asks of the windows and tabs, which only the app can do.
/// Answer with [LadybirdExtensions.answerWindowRequest].
class ExtensionWindowRequest {
  const ExtensionWindowRequest(this.json);

  final Map<String, Object?> json;

  int get id => (json['id'] as num).toInt();

  /// moveTabs, activateTab, setTabPinned, openWindow, changeWindow or
  /// removeWindow.
  String get kind => json['kind'] as String? ?? '';
  int? get viewId => (json['viewId'] as num?)?.toInt();
  int get windowKey => (json['windowKey'] as num?)?.toInt() ?? 0;
  bool get pinned => json['pinned'] as bool? ?? false;
  List<String> get urls => [
    for (final url in json['urls'] as List? ?? []) '$url',
  ];
  bool get isPopup => json['isPopup'] as bool? ?? false;
  bool get isPrivate => json['isPrivate'] as bool? ?? false;
  bool? get focused => json['focused'] as bool?;
  String? get state => json['state'] as String?;
  int? get left => (json['left'] as num?)?.toInt();
  int? get top => (json['top'] as num?)?.toInt();
  int? get width => (json['width'] as num?)?.toInt();
  int? get height => (json['height'] as num?)?.toInt();

  /// For moveTabs: where each tab goes.
  List<({int viewId, int windowKey, int index})> get moves => [
    for (final move in json['moves'] as List? ?? [])
      (
        viewId: ((move as Map)['viewId'] as num).toInt(),
        windowKey: (move['windowKey'] as num).toInt(),
        index: (move['index'] as num).toInt(),
      ),
  ];
}

/// The popup of a toolbar button, which is a view of its own.
sealed class ExtensionPopupEvent {
  const ExtensionPopupEvent(this.viewId);

  final int viewId;
}

class ExtensionPopupOpened extends ExtensionPopupEvent {
  const ExtensionPopupOpened({
    required int viewId,
    required this.ownerViewId,
    required this.extensionId,
    required this.width,
    required this.height,
  }) : super(viewId);

  /// The tab it is part of, or -1.
  final int ownerViewId;
  final String extensionId;
  final int width;
  final int height;
}

class ExtensionPopupResized extends ExtensionPopupEvent {
  const ExtensionPopupResized(super.viewId, this.width, this.height);

  final int width;
  final int height;
}

/// The popup has what it shows and its size, so it may be shown.
class ExtensionPopupReady extends ExtensionPopupEvent {
  const ExtensionPopupReady(super.viewId);
}

class ExtensionPopupClosed extends ExtensionPopupEvent {
  const ExtensionPopupClosed(super.viewId);
}

/// One item of an extension's menu for a toolbar button or a page.
class ExtensionMenuItemInfo {
  const ExtensionMenuItemInfo({
    required this.id,
    required this.parentId,
    required this.type,
    required this.title,
    required this.enabled,
    required this.checked,
  });

  final int id;
  final int? parentId;

  /// normal, checkbox, radio or separator.
  final String type;
  final String title;
  final bool enabled;
  final bool checked;
}

typedef _EventNative = ffi.Void Function(ffi.Pointer<ffi.Char>);
typedef _SetEventCallbackNative =
    ffi.Void Function(ffi.Pointer<ffi.NativeFunction<_EventNative>>);
typedef _SetEventCallback =
    void Function(ffi.Pointer<ffi.NativeFunction<_EventNative>>);
typedef _CommandNative = ffi.Pointer<ffi.Char> Function(ffi.Pointer<ffi.Char>);
typedef _Command = ffi.Pointer<ffi.Char> Function(ffi.Pointer<ffi.Char>);

/// The engine's WebExtensions: it installs, loads and runs them, and this is
/// the app's end of it, which is what shows them and answers for them.
class LadybirdExtensions {
  LadybirdExtensions._();

  static final LadybirdExtensions instance = LadybirdExtensions._();

  final ffi.DynamicLibrary _library = openEngineLibrary();

  late final _SetEventCallback _setEventCallback = _library
      .lookupFunction<_SetEventCallbackNative, _SetEventCallback>(
        'set_extension_event_callback',
      );
  late final _Command _command = _library
      .lookupFunction<_CommandNative, _Command>('extension_command');

  ffi.NativeCallable<_EventNative>? _callable;

  final StreamController<List<ExtensionAction>> _actions =
      StreamController<List<ExtensionAction>>.broadcast();
  final StreamController<ExtensionInstallPrompt> _installPrompts =
      StreamController<ExtensionInstallPrompt>.broadcast();
  final StreamController<ExtensionPermissionPrompt> _permissionPrompts =
      StreamController<ExtensionPermissionPrompt>.broadcast();
  final StreamController<int> _permissionPromptsClosed =
      StreamController<int>.broadcast();
  final StreamController<({String title, String text})> _notices =
      StreamController<({String title, String text})>.broadcast();
  final StreamController<void> _chooseToInstall =
      StreamController<void>.broadcast();
  final StreamController<ExtensionPopupEvent> _popups =
      StreamController<ExtensionPopupEvent>.broadcast();
  final StreamController<ExtensionWindowRequest> _windowRequests =
      StreamController<ExtensionWindowRequest>.broadcast();

  List<ExtensionAction> _currentActions = const [];
  bool _hasLoadedExtensions = false;

  /// The toolbar buttons, each time they change.
  Stream<List<ExtensionAction>> get actions => _actions.stream;
  List<ExtensionAction> get currentActions => _currentActions;
  bool get hasLoadedExtensions => _hasLoadedExtensions;

  /// Asks to install an extension from a packed file, which has the user shown
  /// what it asks for first.
  Stream<ExtensionInstallPrompt> get installPrompts => _installPrompts.stream;
  Stream<ExtensionPermissionPrompt> get permissionPrompts =>
      _permissionPrompts.stream;

  /// The request ID of a permission prompt whose answer is no longer wanted.
  Stream<int> get permissionPromptsClosed => _permissionPromptsClosed.stream;

  /// What became of an install, or why it failed, to tell the user.
  Stream<({String title, String text})> get notices => _notices.stream;

  /// The engine wants the user to pick a packed extension to install.
  Stream<void> get chooseToInstall => _chooseToInstall.stream;
  Stream<ExtensionPopupEvent> get popups => _popups.stream;
  Stream<ExtensionWindowRequest> get windowRequests => _windowRequests.stream;

  /// Starts listening to the engine. The engine must be running.
  void start() {
    if (_callable != null) return;
    final callable = ffi.NativeCallable<_EventNative>.listener(_onEvent);
    _callable = callable;
    _setEventCallback(callable.nativeFunction);
  }

  void stop() {
    final callable = _callable;
    if (callable == null) return;
    _setEventCallback(ffi.nullptr);
    callable.close();
    _callable = null;
  }

  void _onEvent(ffi.Pointer<ffi.Char> pointer) {
    final text = pointer.cast<Utf8>().toDartString();
    malloc.free(pointer);
    final event = (jsonDecode(text) as Map).cast<String, Object?>();
    switch (event['type']) {
      case 'actions':
        _hasLoadedExtensions = event['hasLoadedExtensions'] as bool? ?? false;
        _currentActions = [
          for (final action in event['actions'] as List? ?? [])
            ExtensionAction.fromJson((action as Map).cast()),
        ];
        _actions.add(_currentActions);
      case 'install_prompt':
        _installPrompts.add(ExtensionInstallPrompt.fromJson(event));
      case 'permission_prompt':
        _permissionPrompts.add(ExtensionPermissionPrompt.fromJson(event));
      case 'permission_prompt_close':
        _permissionPromptsClosed.add((event['requestId'] as num).toInt());
      case 'notice':
        _notices.add((
          title: event['title'] as String? ?? '',
          text: event['text'] as String? ?? '',
        ));
      case 'choose_to_install':
        _chooseToInstall.add(null);
      case 'popup_open':
        _popups.add(
          ExtensionPopupOpened(
            viewId: (event['viewId'] as num).toInt(),
            ownerViewId: (event['ownerViewId'] as num?)?.toInt() ?? -1,
            extensionId: event['extensionId'] as String? ?? '',
            width: (event['width'] as num?)?.toInt() ?? 0,
            height: (event['height'] as num?)?.toInt() ?? 0,
          ),
        );
      case 'popup_resize':
        _popups.add(
          ExtensionPopupResized(
            (event['viewId'] as num).toInt(),
            (event['width'] as num?)?.toInt() ?? 0,
            (event['height'] as num?)?.toInt() ?? 0,
          ),
        );
      case 'popup_show':
        _popups.add(ExtensionPopupReady((event['viewId'] as num).toInt()));
      case 'popup_close':
        _popups.add(ExtensionPopupClosed((event['viewId'] as num).toInt()));
      case 'window_request':
        _windowRequests.add(ExtensionWindowRequest(event));
    }
  }

  /// Runs a command. The answer is an object, with an `error` if it failed.
  Map<String, Object?> command(String name, [Map<String, Object?>? arguments]) {
    final text = jsonEncode({'cmd': name, ...?arguments});
    final input = text.toNativeUtf8();
    final output = _command(input.cast());
    malloc.free(input);
    if (output == ffi.nullptr) return {'error': 'The engine is not running'};
    final answer = output.cast<Utf8>().toDartString();
    malloc.free(output);
    final decoded = jsonDecode(answer);
    return decoded is Map ? decoded.cast() : {'result': decoded};
  }

  List<Object?> _commandList(String name, [Map<String, Object?>? arguments]) {
    final text = jsonEncode({'cmd': name, ...?arguments});
    final input = text.toNativeUtf8();
    final output = _command(input.cast());
    malloc.free(input);
    if (output == ffi.nullptr) return const [];
    final answer = output.cast<Utf8>().toDartString();
    malloc.free(output);
    final decoded = jsonDecode(answer);
    return decoded is List ? decoded : const [];
  }

  /// Why a command failed, or null if it did not.
  static String? errorOf(Map<String, Object?> answer) =>
      answer['error'] as String?;

  /// The extensions the user installed.
  List<InstalledExtensionInfo> installed() => [
    for (final entry in _commandList('installed'))
      InstalledExtensionInfo.fromJson((entry as Map).cast()),
  ];

  /// Asks for the toolbar buttons again.
  void refreshActions() => command('actions');

  void installFromFile(String path) =>
      command('install_from_file', {'path': path});

  void answerInstall(int requestId, {required bool accepted}) =>
      command('answer_install', {'requestId': requestId, 'accepted': accepted});

  void answerPermissionPrompt(int requestId, {required bool accepted}) =>
      command('answer_permission', {
        'requestId': requestId,
        'accepted': accepted,
      });

  void setEnabled(String id, {required bool enabled}) =>
      command('set_enabled', {'id': id, 'enabled': enabled});

  void remove(String id) => command('remove', {'id': id});

  /// Returns why it could not be changed, or null.
  String? setPrivateBrowsingAllowed(String id, {required bool allowed}) =>
      errorOf(command('set_private_allowed', {'id': id, 'allowed': allowed}));

  String? setPinned(String id, {required bool pinned}) =>
      errorOf(command('set_pinned', {'id': id, 'pinned': pinned}));

  /// Presses the toolbar button of an extension in a tab: opens its popup, or
  /// tells the extension.
  String? clickAction(int viewId, String extensionId, {bool sidebar = false}) =>
      errorOf(
        command('click_action', {
          'viewId': viewId,
          'extensionId': extensionId,
          'sidebar': sidebar,
        }),
      );

  String? openOptionsPage(int viewId, String extensionId) => errorOf(
    command('open_options', {'viewId': viewId, 'extensionId': extensionId}),
  );

  /// The items of the extension for the menu of its toolbar button.
  List<ExtensionMenuItemInfo> buttonMenu(int viewId, String extensionId) {
    final items = <ExtensionMenuItemInfo>[];
    for (final menu in _commandList('button_menu', {
      'viewId': viewId,
      'extensionId': extensionId,
    })) {
      for (final item in (menu as Map)['items'] as List? ?? []) {
        final entry = (item as Map).cast<String, Object?>();
        items.add(
          ExtensionMenuItemInfo(
            id: (entry['id'] as num).toInt(),
            parentId: (entry['parentId'] as num?)?.toInt(),
            type: entry['type'] as String? ?? 'normal',
            title: entry['title'] as String? ?? '',
            enabled: entry['enabled'] as bool? ?? true,
            checked: entry['checked'] as bool? ?? false,
          ),
        );
      }
    }
    return items;
  }

  void clickMenuItem(int viewId, int itemId, {int modifiers = 0}) => command(
    'click_menu_item',
    {'viewId': viewId, 'itemId': itemId, 'modifiers': modifiers},
  );

  /// The user closed the popup, or clicked away from it.
  void popupDismissed(int viewId) =>
      command('popup_dismissed', {'viewId': viewId});

  /// Tells the engine what a window shows, in full, at each change of it.
  /// [viewIds] are the tabs in order; [current] is the index of the one shown.
  /// Returns whether the engine took the report.
  bool reportWindow({
    required int windowKey,
    required List<int> viewIds,
    required int? current,
    bool isPopup = false,
    bool isPrivate = false,
    bool focused = false,
    bool closing = false,
    String state = 'normal',
    int left = 0,
    int top = 0,
    int width = 0,
    int height = 0,
    int? movedViewId,
  }) =>
      command('window_report', {
        'windowKey': windowKey,
        'viewIds': viewIds,
        'current': current ?? -1,
        'isPopup': isPopup,
        'private': isPrivate,
        'focused': focused,
        'closing': closing,
        'state': state,
        'left': left,
        'top': top,
        'width': width,
        'height': height,
        'movedViewId': ?movedViewId,
      })['accepted'] ==
      true;

  /// Answers a request an extension made of the windows, once done or if it
  /// could not be.
  void answerWindowRequest(int id, {String? error, int? windowKey}) => command(
    'window_request_done',
    {'id': id, 'error': ?error, 'windowKey': ?windowKey},
  );
}
