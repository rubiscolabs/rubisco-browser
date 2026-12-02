#ifndef FLUTTER_PLUGIN_LADYBIRD_PLUGIN_H_
#define FLUTTER_PLUGIN_LADYBIRD_PLUGIN_H_

#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <flutter/plugin_registrar_windows.h>

#include <map>
#include <memory>

#include "ladybird_texture.h"

namespace ladybird {

// Starts the engine, keeps it ticking, and gives each view of the engine a
// Flutter texture to be shown in.
class LadybirdPlugin : public flutter::Plugin {
 public:
  static void RegisterWithRegistrar(flutter::PluginRegistrarWindows* registrar);

  explicit LadybirdPlugin(flutter::PluginRegistrarWindows* registrar);
  ~LadybirdPlugin() override;

  LadybirdPlugin(const LadybirdPlugin&) = delete;
  LadybirdPlugin& operator=(const LadybirdPlugin&) = delete;

 private:
  void HandleMethodCall(
      const flutter::MethodCall<flutter::EncodableValue>& method_call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  void EnsureEngineStarted();

  flutter::PluginRegistrarWindows* registrar_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;

  // The textures that are registered, by Flutter's id for them.
  std::map<int64_t, std::shared_ptr<LadybirdTexture>> textures_;
  // Which of them a view's frames go to. A view can have two while its texture
  // is being replaced.
  std::map<int, int64_t> active_texture_for_view_;

  bool engine_started_ = false;
};

}  // namespace ladybird

#endif  // FLUTTER_PLUGIN_LADYBIRD_PLUGIN_H_
