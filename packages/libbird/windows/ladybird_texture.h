#ifndef FLUTTER_PLUGIN_LADYBIRD_TEXTURE_H_
#define FLUTTER_PLUGIN_LADYBIRD_TEXTURE_H_

#include <d3d11_1.h>
#include <flutter/texture_registrar.h>
#include <wrl/client.h>

#include <cstdint>
#include <memory>
#include <mutex>
#include <vector>

namespace ladybird {

// The Flutter texture a view of the engine is shown in.
//
// The engine draws into Direct3D textures that it shares by handle. Flutter
// draws with ANGLE, whose Direct3D 11 device is found from the render thread, in
// the callback that Flutter calls for the texture's frame. The handle is opened
// on that device, and the texture it gives is Flutter's to use as it is: no
// pixel goes through the CPU. (LADYBIRD_WINDOWS_FRAME_MODE=copy has it copied
// into a texture of the plugin's own on that device first, which is what to try
// if showing the engine's texture itself shows nothing.)
//
// Where the compositor has no such textures, the frames are bitmaps in memory,
// which are uploaded into a texture instead.
class LadybirdTexture : public std::enable_shared_from_this<LadybirdTexture> {
 public:
  LadybirdTexture(int view_id, flutter::TextureRegistrar* registrar);
  ~LadybirdTexture();

  LadybirdTexture(const LadybirdTexture&) = delete;
  LadybirdTexture& operator=(const LadybirdTexture&) = delete;

  // Registers the texture with Flutter, and returns its id, or -1.
  int64_t Register();
  // Gives it back.
  void Unregister();

  // Has the engine tell this texture of its view's frames, or stops that.
  void ListenToFrames();
  void StopListeningToFrames();
  // Another texture of the same view has taken over the engine's frame
  // callback, which this must then leave alone.
  void LetAnotherTextureListen() { listening_ = false; }

  int view_id() const { return view_id_; }
  int64_t texture_id() const { return texture_id_; }

 private:
  struct Opened {
    uint64_t buffer_id = 0;
    Microsoft::WRL::ComPtr<ID3D11Texture2D> texture;
  };

  static void OnFrameReady(void* context);

  // Flutter asks for the surface to show on its render thread.
  const FlutterDesktopGpuSurfaceDescriptor* Obtain(size_t width, size_t height);

  // ANGLE's device, which only the render thread can find out.
  ID3D11Device* AngleDevice();

  // The experiment: hand Flutter the engine's NT shared handle as it is, as a
  // DXGI shared handle surface, with no device of ours and no copy.
  const FlutterDesktopGpuSurfaceDescriptor* ObtainSharedHandle();

  const FlutterDesktopGpuSurfaceDescriptor* ObtainFromD3DFrame(
      ID3D11Device* device);
  const FlutterDesktopGpuSurfaceDescriptor* ObtainFromBitmap(
      ID3D11Device* device);
  const FlutterDesktopGpuSurfaceDescriptor* Describe(ID3D11Texture2D* texture,
                                                     int visible_width,
                                                     int visible_height);

  void Forget();

  const int view_id_;
  flutter::TextureRegistrar* const registrar_;
  std::unique_ptr<flutter::TextureVariant> texture_;
  int64_t texture_id_ = -1;
  bool listening_ = false;

  // Everything below is the render thread's.
  std::mutex mutex_;
  ID3D11Device* angle_device_ = nullptr;
  bool copies_ = false;
  // LADYBIRD_WINDOWS_FRAME_MODE: unset is "shared", a copy into a texture of
  // the plugin's own that Flutter is given by legacy shared handle. "handle"
  // gives the engine's NT handle as it is (ANGLE refuses it), "copy" and
  // "angle" need ANGLE's device (which this Flutter does not give out).
  bool passes_handles_ = false;
  bool shares_copy_ = true;
  Microsoft::WRL::ComPtr<ID3D11Device> own_device_;
  Microsoft::WRL::ComPtr<ID3D11Query> copy_done_query_;
  HANDLE shared_handle_ = nullptr;  // of copy_target_, owned by that texture
  bool EnsureOwnDevice();
  // Draws source into target (BGRA, which is what ANGLE takes from a shared
  // handle; CopyResource cannot change a texture's format).
  bool ConvertInto(ID3D11Texture2D* source, ID3D11Texture2D* target);
  Microsoft::WRL::ComPtr<ID3D11VertexShader> convert_vs_;
  Microsoft::WRL::ComPtr<ID3D11PixelShader> convert_ps_;
  struct HeldHandle {
    uint64_t buffer_id = 0;
    HANDLE handle = nullptr;
  };
  std::vector<HeldHandle> held_handles_;
  bool logged_no_device_ = false;
  bool logged_handle_ = false;
  std::vector<Opened> opened_;
  uint64_t known_buffer_id_ = 0;
  Microsoft::WRL::ComPtr<ID3D11Texture2D> current_;
  int current_visible_width_ = 0;
  int current_visible_height_ = 0;
  // What a frame is copied into, or a bitmap uploaded to.
  Microsoft::WRL::ComPtr<ID3D11Texture2D> copy_target_;
  Microsoft::WRL::ComPtr<ID3D11Texture2D> bitmap_texture_;
  uint64_t last_bitmap_generation_ = 0;
  FlutterDesktopGpuSurfaceDescriptor descriptor_ = {};
};

}  // namespace ladybird

#endif  // FLUTTER_PLUGIN_LADYBIRD_TEXTURE_H_
