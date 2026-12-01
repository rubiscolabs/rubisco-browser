#include "flutter_window.h"

#include <flutter/standard_method_codec.h>

#include <optional>

#include "browser_integration.h"

#include "flutter/generated_plugin_registrant.h"

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

void FlutterWindow::SetInitialLinks(std::vector<std::string> links) {
  pending_links_ = std::move(links);
}

void FlutterWindow::OpenLink(const std::string& link) {
  if (dart_is_ready_ && channel_) {
    channel_->InvokeMethod("openUrl",
                           std::make_unique<flutter::EncodableValue>(link));
  } else {
    pending_links_.push_back(link);
  }
}

void FlutterWindow::HandleBrowserCall(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  const std::string& method = call.method_name();
  if (method == "takePendingUrls") {
    // From here on the app is told of links as they come.
    dart_is_ready_ = true;
    flutter::EncodableList links;
    for (const auto& link : pending_links_)
      links.emplace_back(link);
    pending_links_.clear();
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

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());

  channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      flutter_controller_->engine()->messenger(), "rubisco/platform",
      &flutter::StandardMethodCodec::GetInstance());
  channel_->SetMethodCallHandler([this](const auto& call, auto result) {
    HandleBrowserCall(call, std::move(result));
  });
  // Where other instances of the app send their links.
  MarkAsMainWindow(GetHandle());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  channel_ = nullptr;
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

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
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
