#include "ladybird_texture.h"

#include <windows.h>

#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <cstring>

#include "engine.h"

using Microsoft::WRL::ComPtr;

namespace ladybird {

namespace {

void Log(const char* message) {
  std::fprintf(stderr, "[ladybird][windows] %s\n", message);
  char line[512];
  std::snprintf(line, sizeof(line), "[ladybird][windows] %s\n", message);
  ::OutputDebugStringA(line);
}

void LogHr(const char* what, HRESULT hr) {
  char line[256];
  std::snprintf(line, sizeof(line), "%s failed: 0x%08lx", what,
                static_cast<unsigned long>(hr));
  Log(line);
}

// Enough of EGL to ask ANGLE for its device, which Flutter does not hand to
// plugins. The names are those of EGL_EXT_device_query and of ANGLE's
// EGL_ANGLE_device_d3d.
using EGLDisplay = void*;
using EGLDeviceEXT = void*;
using EGLint = int32_t;
using EGLAttrib = intptr_t;
using EGLBoolean = unsigned int;
constexpr EGLint kEglDeviceExt = 0x322C;
constexpr EGLint kEglD3D11DeviceAngle = 0x33A1;

using GetCurrentDisplayFn = EGLDisplay (*)();
using GetProcAddressFn = void* (*)(const char*);
using QueryDisplayAttribFn = EGLBoolean (*)(EGLDisplay, EGLint, EGLAttrib*);
using QueryDeviceAttribFn = EGLBoolean (*)(EGLDeviceEXT, EGLint, EGLAttrib*);

// The most textures that are held open for the engine's frames: it draws into
// a front buffer, a back buffer and a spare.
constexpr size_t kMaxOpenedTextures = 6;

}  // namespace

LadybirdTexture::LadybirdTexture(int view_id,
                                 flutter::TextureRegistrar* registrar)
    : view_id_(view_id), registrar_(registrar) {
  const char* mode = std::getenv("LADYBIRD_WINDOWS_FRAME_MODE");
  copies_ = mode != nullptr && std::strcmp(mode, "copy") == 0;
}

LadybirdTexture::~LadybirdTexture() {
  Unregister();
}

int64_t LadybirdTexture::Register() {
  if (texture_id_ >= 0)
    return texture_id_;

  // A texture is a type of Flutter's own: the one that is given an
  // ID3D11Texture2D that is on ANGLE's device.
  // Flutter's render thread can be in the callback as the texture goes, so the
  // callback only borrows it.
  std::weak_ptr<LadybirdTexture> weak = weak_from_this();
  texture_ = std::make_unique<flutter::TextureVariant>(
      flutter::GpuSurfaceTexture(
          kFlutterDesktopGpuSurfaceTypeD3d11Texture2D,
          [weak](size_t width, size_t height)
              -> const FlutterDesktopGpuSurfaceDescriptor* {
            auto self = weak.lock();
            return self ? self->Obtain(width, height) : nullptr;
          }));
  texture_id_ = registrar_->RegisterTexture(texture_.get());
  if (texture_id_ < 0)
    texture_.reset();
  return texture_id_;
}

void LadybirdTexture::Unregister() {
  StopListeningToFrames();
  if (texture_id_ < 0)
    return;
  const int64_t id = texture_id_;
  texture_id_ = -1;
  // Flutter's render thread may be in the callback right now. The texture goes
  // when it has said it is done with it.
  auto texture = std::shared_ptr<flutter::TextureVariant>(std::move(texture_));
  registrar_->UnregisterTexture(id, [texture]() mutable { texture.reset(); });
}

void LadybirdTexture::ListenToFrames() {
  if (listening_)
    return;
  listening_ = true;
  ::set_frame_callback(view_id_, &LadybirdTexture::OnFrameReady, this);
}

void LadybirdTexture::StopListeningToFrames() {
  if (!listening_)
    return;
  listening_ = false;
  ::set_frame_callback(view_id_, nullptr, nullptr);
}

void LadybirdTexture::OnFrameReady(void* context) {
  auto* self = static_cast<LadybirdTexture*>(context);
  if (self->texture_id_ >= 0)
    self->registrar_->MarkTextureFrameAvailable(self->texture_id_);
}

ID3D11Device* LadybirdTexture::AngleDevice() {
  HMODULE egl = ::GetModuleHandleW(L"libEGL.dll");
  if (!egl)
    return nullptr;
  auto get_current_display = reinterpret_cast<GetCurrentDisplayFn>(
      ::GetProcAddress(egl, "eglGetCurrentDisplay"));
  auto get_proc_address = reinterpret_cast<GetProcAddressFn>(
      ::GetProcAddress(egl, "eglGetProcAddress"));
  if (!get_current_display || !get_proc_address)
    return nullptr;
  auto query_display_attrib = reinterpret_cast<QueryDisplayAttribFn>(
      get_proc_address("eglQueryDisplayAttribEXT"));
  auto query_device_attrib = reinterpret_cast<QueryDeviceAttribFn>(
      get_proc_address("eglQueryDeviceAttribEXT"));
  if (!query_display_attrib || !query_device_attrib)
    return nullptr;

  // Flutter's context is the one that is current on this thread while it asks
  // for a texture's frame.
  EGLDisplay display = get_current_display();
  if (!display)
    return nullptr;
  EGLAttrib egl_device = 0;
  if (!query_display_attrib(display, kEglDeviceExt, &egl_device) || !egl_device)
    return nullptr;
  EGLAttrib d3d_device = 0;
  if (!query_device_attrib(reinterpret_cast<EGLDeviceEXT>(egl_device),
                           kEglD3D11DeviceAngle, &d3d_device) ||
      !d3d_device)
    return nullptr;
  return reinterpret_cast<ID3D11Device*>(d3d_device);
}

void LadybirdTexture::Forget() {
  opened_.clear();
  known_buffer_id_ = 0;
  current_.Reset();
  copy_target_.Reset();
  bitmap_texture_.Reset();
  last_bitmap_generation_ = 0;
}

const FlutterDesktopGpuSurfaceDescriptor* LadybirdTexture::Describe(
    ID3D11Texture2D* texture, int visible_width, int visible_height) {
  D3D11_TEXTURE2D_DESC description = {};
  texture->GetDesc(&description);

  descriptor_ = {};
  descriptor_.struct_size = sizeof(FlutterDesktopGpuSurfaceDescriptor);
  descriptor_.handle = texture;
  // ANGLE wants the size of the texture itself here.
  descriptor_.width = description.Width;
  descriptor_.height = description.Height;
  descriptor_.visible_width = std::min<size_t>(
      static_cast<size_t>(std::max(visible_width, 0)), description.Width);
  descriptor_.visible_height = std::min<size_t>(
      static_cast<size_t>(std::max(visible_height, 0)), description.Height);
  descriptor_.format = description.Format == DXGI_FORMAT_B8G8R8A8_UNORM
                           ? kFlutterDesktopPixelFormatBGRA8888
                           : kFlutterDesktopPixelFormatRGBA8888;
  return &descriptor_;
}

const FlutterDesktopGpuSurfaceDescriptor* LadybirdTexture::Obtain(
    size_t /*width*/, size_t /*height*/) {
  std::lock_guard<std::mutex> lock(mutex_);

  ID3D11Device* device = AngleDevice();
  if (!device) {
    if (!logged_no_device_) {
      logged_no_device_ = true;
      Log("ANGLE's Direct3D 11 device could not be found, so nothing is shown");
    }
    return nullptr;
  }
  if (device != angle_device_) {
    // A new device has none of what the old one opened.
    Forget();
    angle_device_ = device;
  }

  if (auto* surface = ObtainFromD3DFrame(device))
    return surface;
  return ObtainFromBitmap(device);
}

const FlutterDesktopGpuSurfaceDescriptor* LadybirdTexture::ObtainFromD3DFrame(
    ID3D11Device* device) {
  LadybirdWindowsD3DFrame frame = {};
  if (!::acquire_latest_windows_d3d_frame(view_id_, known_buffer_id_, &frame))
    return nullptr;

  if (frame.handle) {
    // A texture this has not seen. The engine gives a handle only for those.
    HANDLE handle = static_cast<HANDLE>(frame.handle);
    ComPtr<ID3D11Device1> device1;
    ComPtr<ID3D11Texture2D> texture;
    HRESULT hr = device->QueryInterface(IID_PPV_ARGS(&device1));
    if (SUCCEEDED(hr))
      hr = device1->OpenSharedResource1(handle, IID_PPV_ARGS(&texture));
    ::CloseHandle(handle);
    if (FAILED(hr) || !texture) {
      LogHr("Opening the engine's shared texture", hr);
      // Taken as unseen again at the next frame, so that it is tried again.
      known_buffer_id_ = 0;
      return nullptr;
    }

    opened_.erase(std::remove_if(opened_.begin(), opened_.end(),
                                 [&](const Opened& entry) {
                                   return entry.buffer_id == frame.buffer_id;
                                 }),
                  opened_.end());
    opened_.push_back({frame.buffer_id, texture});
    if (opened_.size() > kMaxOpenedTextures)
      opened_.erase(opened_.begin());
    known_buffer_id_ = frame.buffer_id;
  }

  ComPtr<ID3D11Texture2D> source;
  for (const auto& entry : opened_) {
    if (entry.buffer_id == frame.buffer_id) {
      source = entry.texture;
      break;
    }
  }
  if (!source) {
    // The texture was dropped from what is held: it is opened again.
    known_buffer_id_ = 0;
    return nullptr;
  }

  if (!copies_) {
    current_ = source;
    return Describe(current_.Get(), frame.width, frame.height);
  }

  // A texture of this plugin's, which has what ANGLE needs of one.
  D3D11_TEXTURE2D_DESC description = {};
  source->GetDesc(&description);
  D3D11_TEXTURE2D_DESC target_description = {};
  if (copy_target_)
    copy_target_->GetDesc(&target_description);
  if (!copy_target_ || target_description.Width != description.Width ||
      target_description.Height != description.Height ||
      target_description.Format != description.Format) {
    D3D11_TEXTURE2D_DESC wanted = description;
    wanted.MipLevels = 1;
    wanted.ArraySize = 1;
    wanted.SampleDesc.Count = 1;
    wanted.Usage = D3D11_USAGE_DEFAULT;
    wanted.BindFlags = D3D11_BIND_SHADER_RESOURCE | D3D11_BIND_RENDER_TARGET;
    wanted.CPUAccessFlags = 0;
    wanted.MiscFlags = 0;
    copy_target_.Reset();
    HRESULT hr = device->CreateTexture2D(&wanted, nullptr, &copy_target_);
    if (FAILED(hr)) {
      LogHr("Making a texture to copy the frame into", hr);
      return nullptr;
    }
  }
  ComPtr<ID3D11DeviceContext> context;
  device->GetImmediateContext(&context);
  context->CopyResource(copy_target_.Get(), source.Get());
  current_ = copy_target_;
  return Describe(current_.Get(), frame.width, frame.height);
}

const FlutterDesktopGpuSurfaceDescriptor* LadybirdTexture::ObtainFromBitmap(
    ID3D11Device* device) {
  const uint8_t* pixels = nullptr;
  int width = 0;
  int height = 0;
  int pitch = 0;
  uint64_t generation = 0;
  void* frame_handle = nullptr;
  if (!::acquire_latest_frame(view_id_, &pixels, &width, &height, &pitch,
                              &generation, &frame_handle))
    return nullptr;

  const FlutterDesktopGpuSurfaceDescriptor* surface = nullptr;
  if (width > 0 && height > 0 && pixels) {
    D3D11_TEXTURE2D_DESC description = {};
    if (bitmap_texture_)
      bitmap_texture_->GetDesc(&description);
    if (!bitmap_texture_ || description.Width != static_cast<UINT>(width) ||
        description.Height != static_cast<UINT>(height)) {
      D3D11_TEXTURE2D_DESC wanted = {};
      wanted.Width = static_cast<UINT>(width);
      wanted.Height = static_cast<UINT>(height);
      wanted.MipLevels = 1;
      wanted.ArraySize = 1;
      // The engine's bitmaps are BGRA with premultiplied alpha.
      wanted.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
      wanted.SampleDesc.Count = 1;
      wanted.Usage = D3D11_USAGE_DEFAULT;
      wanted.BindFlags = D3D11_BIND_SHADER_RESOURCE | D3D11_BIND_RENDER_TARGET;
      bitmap_texture_.Reset();
      last_bitmap_generation_ = 0;
      HRESULT hr = device->CreateTexture2D(&wanted, nullptr, &bitmap_texture_);
      if (FAILED(hr))
        LogHr("Making a texture for the engine's bitmaps", hr);
    }
    if (bitmap_texture_) {
      if (generation != last_bitmap_generation_) {
        ComPtr<ID3D11DeviceContext> context;
        device->GetImmediateContext(&context);
        context->UpdateSubresource(bitmap_texture_.Get(), 0, nullptr, pixels,
                                   static_cast<UINT>(pitch), 0);
        last_bitmap_generation_ = generation;
      }
      current_ = bitmap_texture_;
      surface = Describe(current_.Get(), width, height);
    }
  }
  ::release_latest_frame(frame_handle);
  return surface;
}

}  // namespace ladybird
