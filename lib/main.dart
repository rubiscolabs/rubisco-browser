import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:bird_ui/bird_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart'
    show Brightness, MaterialApp, ThemeMode;
import 'package:bird_core/bird_core.dart';
import 'package:rubisco_browser/features/default_browser/external_links.dart';
import 'package:rubisco_browser/features/passkeys/platform_passkeys.dart';
import 'package:rubisco_browser/features/devtools/browser_devtools.dart';
import 'package:rubisco_browser/features/downloads/downloads_bootstrap.dart';
import 'package:rubisco_browser/features/extensions/app_browser_bridge.dart';
import 'package:rubisco_browser/features/router/controller.dart';
import 'package:rubisco_browser/features/mobile/mobile_platform.dart';
import 'package:rubisco_browser/features/mobile/theme/mobile_theme.dart';
import 'package:rubisco_browser/features/settings/settings_controller.dart';
import 'package:rubisco_browser/features/windows/browser_shell.dart';
import 'package:rubisco_browser/features/windows/legacy_window_system.dart';
import 'package:rubisco_browser/features/windows/linux/linux_multi_window_app.dart';
import 'package:rubisco_browser/features/windows/linux/linux_window_system.dart';
import 'package:rubisco_browser/features/windows/macos/mac_devtools_windows.dart';
import 'package:rubisco_browser/features/windows/macos/mac_window_system.dart';
import 'package:rubisco_browser/features/windows/macos/multi_window_app.dart';
import 'package:rubisco_browser/features/windows/window_scope.dart';
import 'package:rubisco_browser/features/windows/window_system.dart';
import 'package:rubisco_browser/features/windows/windows/windows_multi_window_app.dart';
import 'package:rubisco_browser/features/windows/windows/windows_window_system.dart';
import 'package:window_manager/window_manager.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await initializeDownloads();

  // macOS, Linux and Windows give each browser window a window of its own.
  // Elsewhere the app is one window, or the screen. A Linux or Windows build
  // without Flutter's windowing feature, which only the master channel has, is
  // one window too, and so is a Linux phone, where the app is the screen.
  if (Platform.isMacOS) {
    _runMultiWindow();
  } else if (Platform.isLinux && windowingIsAvailable && !isLinuxPhone) {
    _runLinuxMultiWindow();
  } else if (Platform.isWindows) {
    // The Windows runner makes no window of its own, so there is nothing to
    // show this in but the log without windowing.
    if (!windowingIsAvailable) {
      throw UnsupportedError(
        "Rubisco Browser needs Flutter's windowing feature on Windows. Use "
        'the master channel with `flutter: config: enable-windowing: true` in '
        'pubspec.yaml.',
      );
    }
    _runWindowsMultiWindow();
  } else {
    await _runSingleWindow();
  }
}

ProviderContainer _createContainer(WindowSystem windows) => ProviderContainer(
  overrides: [
    windowSystemProvider.overrideWithValue(windows),
    // Extensions run in the app's tabs and run their background pages
    // in views of their own.
    browserBridgeProvider.overrideWith((ref) => AppBrowserBridge(ref)),
  ],
);

void _runMultiWindow() {
  if (!windowingIsAvailable) {
    // The macOS runner makes no window of its own, so there is nothing to show
    // this in but the log.
    throw UnsupportedError(
      'Rubisco Browser needs Flutter\'s windowing feature on macOS. Use the master '
      'channel (puro flutter ...) with `flutter: config: enable-windowing: '
      'true` in pubspec.yaml.',
    );
  }

  final windows = MacWindowSystem();
  final container = _createContainer(windows);

  // The shell first: it listens for what pages do to tabs, and making its
  // first tab is what starts the engine.
  final shell = container.read(browserShellProvider);
  // The engine is up now, so its settings can be read before the first window
  // is built from them.
  container.read(settingsProvider);
  windows.onCloseRequested = shell.closeWindow;
  windows.pictureInPicture.onReturnToTab = (tabId) {
    shell.showTab(tabId);
    final window = shell.session.windowOfTab(tabId);
    if (window != null) windows.raise(window.id);
  };
  windows.start(container);

  // Extensions run for the life of the app, whichever windows come and go. The
  // provider is only built once.
  container.read(extensionServiceProvider);

  // Links other apps open with this one, once it is the default browser.
  unawaited(ExternalLinks.instance.start(container));

  // From the start, so that pages offer "Inspect" before the tools are opened.
  final devTools = MacDevToolsWindows(container.read(devToolsProvider)!);

  runWidget(
    UncontrolledProviderScope(
      container: container,
      child: MultiWindowApp(system: windows, devTools: devTools),
    ),
  );
}

void _runLinuxMultiWindow() {
  final windows = LinuxWindowSystem();
  final container = _createContainer(windows);

  // The same order as on macOS, for the same reasons.
  final shell = container.read(browserShellProvider);
  container.read(settingsProvider);
  windows.onCloseRequested = shell.closeWindow;
  windows.start(container);
  container.read(extensionServiceProvider);
  container.read(devToolsProvider);
  unawaited(usePlatformPasskeys());
  unawaited(ExternalLinks.instance.start(container));

  runWidget(
    UncontrolledProviderScope(
      container: container,
      child: LinuxMultiWindowApp(system: windows),
    ),
  );
}

void _runWindowsMultiWindow() {
  final windows = WindowsWindowSystem();
  final container = _createContainer(windows);

  // The same order as on macOS, for the same reasons.
  final shell = container.read(browserShellProvider);
  container.read(settingsProvider);
  windows.onCloseRequested = shell.closeWindow;
  windows.start(container);
  container.read(extensionServiceProvider);
  container.read(devToolsProvider);
  unawaited(usePlatformPasskeys());
  unawaited(ExternalLinks.instance.start(container));

  runWidget(
    UncontrolledProviderScope(
      container: container,
      child: WindowsMultiWindowApp(system: windows),
    ),
  );
}

Future<void> _runSingleWindow() async {
  // A Linux phone's window is the screen, sized and decorated by the system:
  // the runner leaves it undecorated, and there is nothing to set up here.
  final isDesktop = (Platform.isLinux && !isLinuxPhone) || Platform.isWindows;

  if (isDesktop) {
    await windowManager.ensureInitialized();
    const initialSize = Size(800, 600);
    const windowOptions = WindowOptions(
      minimumSize: initialSize,
      size: initialSize,
      center: true,
      titleBarStyle: TitleBarStyle.hidden,
      // Keep real native caption buttons when titlebar is hidden.
      windowButtonVisibility: true,
    );

    await windowManager.waitUntilReadyToShow(windowOptions, () async {
      // Only macOS has it: elsewhere it is a missing method, which would end
      // this before the window is shown.
      if (Platform.isMacOS) await windowManager.setMovable(false);
      await windowManager.show();
      await windowManager.focus();
    });
  }

  final container = _createContainer(
    isDesktop ? SingleWindowSystem() : NoWindowSystem(),
  );

  runApp(
    UncontrolledProviderScope(container: container, child: const MainApp()),
  );
}

/// The app where it is one window: its tabs are routes.
class MainApp extends ConsumerStatefulWidget {
  const MainApp({super.key});

  @override
  ConsumerState<MainApp> createState() => _MainAppState();
}

class _MainAppState extends ConsumerState<MainApp> {
  late final int _windowId;

  @override
  void initState() {
    super.initState();
    // The shell starts listening to tabs, and makes the first one.
    final shell = ref.read(browserShellProvider);
    // The engine is up now, so its settings can be read before the first
    // frame is built from them.
    ref.read(settingsProvider);
    // From the start, so that pages offer "Inspect" before the tools are opened.
    ref.read(devToolsProvider);
    unawaited(usePlatformPasskeys());
    _windowId = ref.read(browserSessionProvider).windows.first.id;
    // Not while widgets are being built, when providers cannot change.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      shell.keepOnlyWindow();
      // Links other apps open with this one, once it is the default browser.
      unawaited(
        ExternalLinks.instance.start(ProviderScope.containerOf(context)),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    return BrowserWindowScope(
      windowId: _windowId,
      child: usesMobileInterface ? _mobileApp() : _desktopApp(),
    );
  }

  // A browser is not left by going back from its first page.
  Widget _keepOpen(Widget? child) =>
      PopScope(canPop: false, child: child ?? const SizedBox.shrink());

  Widget _desktopApp() => BirdApp.router(
    routerConfig: routerController,
    themeMode: ref.watch(interfaceThemeModeProvider),
    builder: (context, child) => _keepOpen(child),
  );

  Widget _mobileApp() => MaterialApp.router(
    routerConfig: routerController,
    themeMode: switch (ref.watch(interfaceThemeModeProvider)) {
      BirdThemeMode.light => ThemeMode.light,
      BirdThemeMode.dark => ThemeMode.dark,
      BirdThemeMode.system => ThemeMode.system,
    },
    theme: mobileTheme(Brightness.light),
    darkTheme: mobileTheme(Brightness.dark),
    builder: (context, child) =>
        _keepOpen(isLinuxPhone ? _withPhoneSafeArea(context, child) : child),
  );

  // A Linux phone draws the app under its status bar and says nothing of it
  // to Flutter: given as the view's padding, the mobile widgets keep clear of
  // it as they do of Android's, with the top bar's colour going on under it.
  Widget _withPhoneSafeArea(BuildContext context, Widget? child) {
    final media = MediaQuery.of(context);
    final inset = linuxPhoneSafeArea / media.devicePixelRatio;
    EdgeInsets atLeast(EdgeInsets padding) => EdgeInsets.fromLTRB(
      math.max(padding.left, inset.left),
      math.max(padding.top, inset.top),
      math.max(padding.right, inset.right),
      math.max(padding.bottom, inset.bottom),
    );
    return MediaQuery(
      data: media.copyWith(
        padding: atLeast(media.padding),
        viewPadding: atLeast(media.viewPadding),
      ),
      child: child ?? const SizedBox.shrink(),
    );
  }
}
