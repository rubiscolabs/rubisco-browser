#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include "browser_integration.h"
#include "flutter_window.h"
#include "utils.h"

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

  FlutterWindow window(project);
  window.SetInitialLinks(links);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 720);
  if (!window.Create(L"Rubisco Browser", origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  if (single_instance)
    ::CloseHandle(single_instance);
  ::CoUninitialize();
  return EXIT_SUCCESS;
}
