#include "ladybird_plugin.h"

#include <windows.h>

#include <flutter/standard_method_codec.h>

#include <atomic>
#include <memory>
#include <string>
#include <thread>

#include "engine.h"

namespace ladybird {

namespace {

// How the engine is given its turn, as the Linux plugin gives it one every
// millisecond. Windows' own timers are no finer than some 15 ms, so a thread
// waits on one that is, and asks the platform thread to tick.
class Ticker {
 public:
  explicit Ticker(flutter::PluginRegistrarWindows* registrar)
      : registrar_(registrar), state_(std::make_shared<State>()) {
    thread_ = std::thread([registrar = registrar_, state = state_]() {
      HANDLE timer = ::CreateWaitableTimerExW(
          nullptr, nullptr, CREATE_WAITABLE_TIMER_HIGH_RESOLUTION,
          TIMER_ALL_ACCESS);
      if (!timer)
        timer = ::CreateWaitableTimerW(nullptr, FALSE, nullptr);
      LARGE_INTEGER due;
      due.QuadPart = -10000;  // 1 ms, in 100 ns steps, from now.
      if (timer)
        ::SetWaitableTimer(timer, &due, 1, nullptr, nullptr, FALSE);

      while (state->alive.load()) {
        if (timer)
          ::WaitForSingleObject(timer, 100);
        else
          ::Sleep(1);
        // One tick waits at a time, so that a busy platform thread is not
        // buried in them.
        if (!state->alive.load() || state->pending.exchange(true))
          continue;
        registrar->PostPlatformThreadTask([state]() {
          if (state->alive.load())
            ::tick_ladybird();
          state->pending.store(false);
        });
      }
      if (timer)
        ::CloseHandle(timer);
    });
  }

  ~Ticker() {
    state_->alive.store(false);
    if (thread_.joinable())
      thread_.join();
  }

 private:
  struct State {
    std::atomic<bool> alive{true};
    std::atomic<bool> pending{false};
  };

  flutter::PluginRegistrarWindows* registrar_;
  std::shared_ptr<State> state_;
  std::thread thread_;
};

std::unique_ptr<Ticker> g_ticker;

bool IntArgument(const flutter::EncodableValue* value, int64_t* out) {
  if (const auto* as_int = std::get_if<int32_t>(value)) {
    *out = *as_int;
    return true;
  }
  if (const auto* as_long = std::get_if<int64_t>(value)) {
    *out = *as_long;
    return true;
  }
  return false;
}

}  // namespace

// static
void LadybirdPlugin::RegisterWithRegistrar(
    flutter::PluginRegistrarWindows* registrar) {
  auto plugin = std::make_unique<LadybirdPlugin>(registrar);
  registrar->AddPlugin(std::move(plugin));
}

LadybirdPlugin::LadybirdPlugin(flutter::PluginRegistrarWindows* registrar)
    : registrar_(registrar) {
  channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          registrar->messenger(), "ladybird",
          &flutter::StandardMethodCodec::GetInstance());
  channel_->SetMethodCallHandler([this](const auto& call, auto result) {
    HandleMethodCall(call, std::move(result));
  });
}

LadybirdPlugin::~LadybirdPlugin() {
  g_ticker.reset();
  for (auto& entry : textures_)
    entry.second->Unregister();
  textures_.clear();
}

void LadybirdPlugin::EnsureEngineStarted() {
  if (engine_started_)
    return;
  engine_started_ = true;
  ::init_ladybird();
  g_ticker = std::make_unique<Ticker>(registrar_);
}

void LadybirdPlugin::HandleMethodCall(
    const flutter::MethodCall<flutter::EncodableValue>& method_call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  EnsureEngineStarted();
  const std::string& method = method_call.method_name();

  if (method == "getPlatformVersion") {
    result->Success(flutter::EncodableValue("Windows"));
    return;
  }

  if (method == "createTexture") {
    int64_t view_id = 0;
    const auto* argument = method_call.arguments();
    if (!argument || !IntArgument(argument, &view_id)) {
      result->Error("INVALID_ARGS", "Expected int viewId");
      return;
    }

    // A view has one texture at a time listening: its replacement's.
    auto previous = active_texture_for_view_.find(static_cast<int>(view_id));
    if (previous != active_texture_for_view_.end()) {
      auto old_texture = textures_.find(previous->second);
      if (old_texture != textures_.end())
        old_texture->second->LetAnotherTextureListen();
    }

    auto texture = std::make_shared<LadybirdTexture>(
        static_cast<int>(view_id), registrar_->texture_registrar());
    int64_t texture_id = texture->Register();
    if (texture_id < 0) {
      result->Error("TEXTURE_FAILED", "Flutter would not register a texture");
      return;
    }
    // From now on the engine's frames for the view go to this texture.
    texture->ListenToFrames();
    textures_[texture_id] = texture;
    active_texture_for_view_[static_cast<int>(view_id)] = texture_id;
    result->Success(flutter::EncodableValue(texture_id));
    return;
  }

  if (method == "unregisterTexture") {
    int64_t texture_id = 0;
    const auto* argument = method_call.arguments();
    if (!argument || !IntArgument(argument, &texture_id)) {
      result->Error("INVALID_ARGS", "Expected int textureId");
      return;
    }

    auto it = textures_.find(texture_id);
    if (it != textures_.end()) {
      auto texture = it->second;
      auto active = active_texture_for_view_.find(texture->view_id());
      if (active != active_texture_for_view_.end() &&
          active->second == texture_id)
        active_texture_for_view_.erase(active);
      // Only the texture that is listening clears the view's callback.
      texture->Unregister();
      textures_.erase(it);
    }
    result->Success();
    return;
  }

  result->NotImplemented();
}

}  // namespace ladybird
