#include "ladybird_texture.h"

#include <windows.h>
#include <d3dcompiler.h>
#include <dxgi.h>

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
  const bool is_handle = mode && std::strcmp(mode, "handle") == 0;
  const bool is_copy = mode && std::strcmp(mode, "copy") == 0;
  const bool is_angle = mode && std::strcmp(mode, "angle") == 0;
  copies_ = is_copy;
  passes_handles_ = is_handle;
  shares_copy_ = !is_handle && !is_copy && !is_angle;
  if (shares_copy_)
    copies_ = true;
}

LadybirdTexture::~LadybirdTexture() {
  Unregister();
  Forget();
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
          (passes_handles_ || shares_copy_)
              ? kFlutterDesktopGpuSurfaceTypeDxgiSharedHandle
                          : kFlutterDesktopGpuSurfaceTypeD3d11Texture2D,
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
  for (auto& held : held_handles_)
    ::CloseHandle(held.handle);
  held_handles_.clear();
  opened_.clear();
  known_buffer_id_ = 0;
  current_.Reset();
  copy_target_.Reset();
  shared_handle_ = nullptr;
  bitmap_texture_.Reset();
  last_bitmap_generation_ = 0;
}

bool LadybirdTexture::ConvertInto(ID3D11Texture2D* source,
                                  ID3D11Texture2D* target) {
  ID3D11Device* device = own_device_.Get();
  if (!convert_vs_ || !convert_ps_) {
    static const char kShader[] =
        "Texture2D source : register(t0);\n"
        "float4 vs(uint id : SV_VertexID, out float4 pos : SV_Position) : TEXCOORD0 {\n"
        "  float2 uv = float2((id << 1) & 2, id & 2);\n"
        "  pos = float4(uv * float2(2, -2) + float2(-1, 1), 0, 1);\n"
        "  return float4(uv, 0, 0);\n"
        "}\n"
        "float4 ps(float4 pos : SV_Position, float4 uv : TEXCOORD0) : SV_Target {\n"
        "  return source.Load(int3(pos.xy, 0));\n"
        "}\n";
    ComPtr<ID3DBlob> vs_blob, ps_blob, errors;
    HRESULT hr = ::D3DCompile(kShader, sizeof(kShader) - 1, nullptr, nullptr,
                              nullptr, "vs", "vs_4_0", 0, 0, &vs_blob, &errors);
    if (SUCCEEDED(hr))
      hr = ::D3DCompile(kShader, sizeof(kShader) - 1, nullptr, nullptr, nullptr,
                        "ps", "ps_4_0", 0, 0, &ps_blob, &errors);
    if (FAILED(hr)) {
      LogHr("Compiling the shaders that convert frames", hr);
      if (errors)
        Log(static_cast<const char*>(errors->GetBufferPointer()));
      return false;
    }
    if (FAILED(device->CreateVertexShader(vs_blob->GetBufferPointer(),
                                          vs_blob->GetBufferSize(), nullptr,
                                          &convert_vs_)) ||
        FAILED(device->CreatePixelShader(ps_blob->GetBufferPointer(),
                                         ps_blob->GetBufferSize(), nullptr,
                                         &convert_ps_))) {
      Log("Making the shaders that convert frames failed");
      return false;
    }
  }

  ComPtr<ID3D11ShaderResourceView> srv;
  HRESULT hr = device->CreateShaderResourceView(source, nullptr, &srv);
  if (FAILED(hr)) {
    LogHr("Reading the engine's texture in a shader", hr);
    return false;
  }
  ComPtr<ID3D11RenderTargetView> rtv;
  hr = device->CreateRenderTargetView(target, nullptr, &rtv);
  if (FAILED(hr)) {
    LogHr("Drawing into the shared texture", hr);
    return false;
  }
  D3D11_TEXTURE2D_DESC description = {};
  target->GetDesc(&description);

  ComPtr<ID3D11DeviceContext> context;
  device->GetImmediateContext(&context);
  ID3D11RenderTargetView* targets[] = {rtv.Get()};
  context->OMSetRenderTargets(1, targets, nullptr);
  D3D11_VIEWPORT viewport = {0, 0, static_cast<float>(description.Width),
                             static_cast<float>(description.Height), 0, 1};
  context->RSSetViewports(1, &viewport);
  context->IASetInputLayout(nullptr);
  context->IASetPrimitiveTopology(D3D11_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
  context->VSSetShader(convert_vs_.Get(), nullptr, 0);
  context->PSSetShader(convert_ps_.Get(), nullptr, 0);
  ID3D11ShaderResourceView* views[] = {srv.Get()};
  context->PSSetShaderResources(0, 1, views);
  context->Draw(3, 0);
  ID3D11ShaderResourceView* no_views[] = {nullptr};
  context->PSSetShaderResources(0, 1, no_views);
  context->OMSetRenderTargets(0, nullptr, nullptr);
  return true;
}

bool LadybirdTexture::EnsureOwnDevice() {
  if (own_device_)
    return true;
  const D3D_FEATURE_LEVEL levels[] = {D3D_FEATURE_LEVEL_11_1,
                                      D3D_FEATURE_LEVEL_11_0};
  HRESULT hr = ::D3D11CreateDevice(
      nullptr, D3D_DRIVER_TYPE_HARDWARE, nullptr,
      D3D11_CREATE_DEVICE_BGRA_SUPPORT, levels, 2, D3D11_SDK_VERSION,
      &own_device_, nullptr, nullptr);
  if (FAILED(hr)) {
    LogHr("Making the plugin's Direct3D 11 device", hr);
    own_device_.Reset();
    return false;
  }
  D3D11_QUERY_DESC query = {D3D11_QUERY_EVENT, 0};
  own_device_->CreateQuery(&query, &copy_done_query_);
  return true;
}

const FlutterDesktopGpuSurfaceDescriptor* LadybirdTexture::Describe(
    ID3D11Texture2D* texture, int visible_width, int visible_height) {
  D3D11_TEXTURE2D_DESC description = {};
  texture->GetDesc(&description);

  descriptor_ = {};
  descriptor_.struct_size = sizeof(FlutterDesktopGpuSurfaceDescriptor);
  descriptor_.handle = shares_copy_ ? static_cast<void*>(shared_handle_)
                                    : static_cast<void*>(texture);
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

  if (passes_handles_)
    return ObtainSharedHandle();

  ID3D11Device* device = nullptr;
  if (shares_copy_) {
    if (EnsureOwnDevice())
      device = own_device_.Get();
  } else {
    device = AngleDevice();
  }
  if (!device) {
    if (!logged_no_device_) {
      logged_no_device_ = true;
      Log(shares_copy_ ? "No Direct3D 11 device could be made, so nothing is shown"
                       : "ANGLE's Direct3D 11 device could not be found, so nothing is shown");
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

const FlutterDesktopGpuSurfaceDescriptor* LadybirdTexture::ObtainSharedHandle() {
  LadybirdWindowsD3DFrame frame = {};
  if (!::acquire_latest_windows_d3d_frame(view_id_, known_buffer_id_, &frame))
    return nullptr;

  if (frame.handle) {
    // A texture this has not seen. Its handle is this plugin's to close.
    held_handles_.erase(
        std::remove_if(held_handles_.begin(), held_handles_.end(),
                       [&](const HeldHandle& held) {
                         if (held.buffer_id != frame.buffer_id)
                           return false;
                         ::CloseHandle(held.handle);
                         return true;
                       }),
        held_handles_.end());
    held_handles_.push_back({frame.buffer_id, static_cast<HANDLE>(frame.handle)});
    if (held_handles_.size() > kMaxOpenedTextures) {
      ::CloseHandle(held_handles_.front().handle);
      held_handles_.erase(held_handles_.begin());
    }
    known_buffer_id_ = frame.buffer_id;
  }

  HANDLE handle = nullptr;
  for (const auto& held : held_handles_) {
    if (held.buffer_id == frame.buffer_id) {
      handle = held.handle;
      break;
    }
  }
  if (!handle) {
    // Dropped from what is held: taken as unseen again at the next frame.
    known_buffer_id_ = 0;
    return nullptr;
  }

  if (!logged_handle_) {
    logged_handle_ = true;
    Log("Handing the engine's shared handle to Flutter as it is");
  }
  descriptor_ = {};
  descriptor_.struct_size = sizeof(FlutterDesktopGpuSurfaceDescriptor);
  descriptor_.handle = handle;
  descriptor_.width = static_cast<size_t>(std::max(frame.width, 0));
  descriptor_.height = static_cast<size_t>(std::max(frame.height, 0));
  descriptor_.visible_width = descriptor_.width;
  descriptor_.visible_height = descriptor_.height;
  descriptor_.format = kFlutterDesktopPixelFormatRGBA8888;
  return &descriptor_;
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
      target_description.Format !=
          (shares_copy_ ? DXGI_FORMAT_B8G8R8A8_UNORM : description.Format)) {
    D3D11_TEXTURE2D_DESC wanted = description;
    if (shares_copy_)
      wanted.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
    wanted.MipLevels = 1;
    wanted.ArraySize = 1;
    wanted.SampleDesc.Count = 1;
    wanted.Usage = D3D11_USAGE_DEFAULT;
    wanted.BindFlags = D3D11_BIND_SHADER_RESOURCE | D3D11_BIND_RENDER_TARGET;
    wanted.CPUAccessFlags = 0;
    wanted.MiscFlags = shares_copy_ ? D3D11_RESOURCE_MISC_SHARED : 0;
    copy_target_.Reset();
    shared_handle_ = nullptr;
    HRESULT hr = device->CreateTexture2D(&wanted, nullptr, &copy_target_);
    if (FAILED(hr)) {
      LogHr("Making a texture to copy the frame into", hr);
      return nullptr;
    }
    if (shares_copy_) {
      ComPtr<IDXGIResource> resource;
      if (FAILED(copy_target_.As(&resource)) ||
          FAILED(resource->GetSharedHandle(&shared_handle_)) ||
          !shared_handle_) {
        Log("The copy's shared handle could not be had");
        copy_target_.Reset();
        return nullptr;
      }
    }
  }
  ComPtr<ID3D11DeviceContext> context;
  device->GetImmediateContext(&context);
  if (shares_copy_) {
    if (!ConvertInto(source.Get(), copy_target_.Get()))
      return nullptr;
  } else {
    context->CopyResource(copy_target_.Get(), source.Get());
  }
  if (shares_copy_) {
    // Flutter reads this on another device: the copy has to be finished first.
    context->Flush();
    if (copy_done_query_) {
      context->End(copy_done_query_.Get());
      for (int i = 0; i < 2000; ++i) {
        if (context->GetData(copy_done_query_.Get(), nullptr, 0, 0) == S_OK)
          break;
        ::Sleep(0);
      }
    }
  }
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
