#include "include/ladybird/ladybird_plugin_c_api.h"

#include <flutter/plugin_registrar_windows.h>

#include "ladybird_plugin.h"

void LadybirdPluginCApiRegisterWithRegistrar(
    FlutterDesktopPluginRegistrarRef registrar) {
  ladybird::LadybirdPlugin::RegisterWithRegistrar(
      flutter::PluginRegistrarManager::GetInstance()
          ->GetRegistrar<flutter::PluginRegistrarWindows>(registrar));
}
