#include <flutter/dart_project.h>
#include <flutter/flutter_engine.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <windows.h>

#include <memory>
#include <vector>

#include "browser_integration.h"
#include "flutter/generated_plugin_registrant.h"
#include "utils.h"

namespace {

// The app has no window of its own: Dart makes one for each browser window
// (Flutter's windowing API). What is left for the runner is the engine, and
// somewhere for other starts of the app to send their links, which is a window
// nobody sees.
constexpr wchar_t kHostClassName[] = L"FLUTTER_RUNNER_WIN32_WINDOW";

flutter::FlutterEngine* g_engine = nullptr;
std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> g_channel;
std::vector<std::string> g_pending_links;
bool g_dart_is_ready = false;

void OpenLink(const std::string& link) {
  if (g_dart_is_ready && g_channel) {
    g_channel->InvokeMethod("openUrl",
                            std::make_unique<flutter::EncodableValue>(link));
  } else {
    g_pending_links.push_back(link);
  }
}

void HandleBrowserCall(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  const std::string& method = call.method_name();
  if (method == "takePendingUrls") {
    // From here on the app is told of links as they come.
    g_dart_is_ready = true;
    flutter::EncodableList links;
    for (const auto& link : g_pending_links)
      links.emplace_back(link);
    g_pending_links.clear();
    result->Success(flutter::EncodableValue(std::move(links)));
  } else if (method == "isDefaultBrowser") {
    result->Success(flutter::EncodableValue(IsDefaultBrowser()));
  } else if (method == "requestDefaultBrowser") {
    // The user chooses in the settings this opens, so it is not so yet.
    RequestDefaultBrowser();
    result->Success(flutter::EncodableValue(IsDefaultBrowser()));
  } else {
    result->NotImplemented();
  }
}

LRESULT CALLBACK HostProc(HWND hwnd, UINT message, WPARAM wparam,
                          LPARAM lparam) {
  switch (message) {
    case WM_COPYDATA:
      // Another start of the app, which handed its links to this one.
      if (IsLinksMessage(lparam)) {
        for (const auto& link : LinksFromCopyData(lparam))
          OpenLink(link);
        return TRUE;
      }
      break;
    case WM_FONTCHANGE:
      if (g_engine)
        g_engine->ReloadSystemFonts();
      break;
  }
  return ::DefWindowProc(hwnd, message, wparam, lparam);
}

HWND CreateHostWindow(HINSTANCE instance) {
  WNDCLASS window_class = {};
  window_class.lpfnWndProc = HostProc;
  window_class.hInstance = instance;
  window_class.lpszClassName = kHostClassName;
  ::RegisterClass(&window_class);
  // A window that is never shown, and is not a message-only one, which
  // EnumWindows (how another start finds this) does not list.
  HWND host = ::CreateWindowEx(WS_EX_TOOLWINDOW, kHostClassName,
                               L"Rubisco Browser", WS_POPUP, 0, 0, 0, 0,
                               nullptr, nullptr, instance, nullptr);
  if (host)
    MarkAsMainWindow(host);
  return host;
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();
  std::vector<std::string> links = LinksFromArguments(command_line_arguments);

  // A browser is one program however many times it is started: the second
  // start hands its links to the first, and ends.
  HANDLE single_instance = nullptr;
  if (WantsSingleInstance()) {
    single_instance =
        ::CreateMutexW(nullptr, TRUE, L"Local\\dev.rubiscolabs.browser.instance");
    if (single_instance && ::GetLastError() == ERROR_ALREADY_EXISTS) {
      if (HWND running = FindRunningWindow()) {
        SendLinksToWindow(running, links);
        ::CloseHandle(single_instance);
        ::CoUninitialize();
        return EXIT_SUCCESS;
      }
      // The first one has no window yet, or none to be found: this one carries
      // on as one of its own, rather than lose the links.
    }
  }

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  g_pending_links = links;

  HWND host = CreateHostWindow(instance);
  if (!host)
    return EXIT_FAILURE;

  flutter::FlutterEngine engine(project);
  g_engine = &engine;
  RegisterPlugins(&engine);
  g_channel = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      engine.messenger(), "rubisco/platform",
      &flutter::StandardMethodCodec::GetInstance());
  g_channel->SetMethodCallHandler(
      [](const auto& call, auto result) {
        HandleBrowserCall(call, std::move(result));
      });
  if (!engine.Run())
    return EXIT_FAILURE;

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  g_channel = nullptr;
  g_engine = nullptr;
  ::DestroyWindow(host);

  if (single_instance)
    ::CloseHandle(single_instance);
  ::CoUninitialize();
  return EXIT_SUCCESS;
}
