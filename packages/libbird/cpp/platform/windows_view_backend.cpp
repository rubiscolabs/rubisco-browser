#include "windows_view_backend.h"

#ifdef _WIN32

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <shellapi.h>

#include <cstring>
#include <string>

static std::wstring widen(char const *utf8) {
  int length = ::MultiByteToWideChar(CP_UTF8, 0, utf8, -1, nullptr, 0);
  if (length <= 0)
    return {};
  std::wstring wide(static_cast<size_t>(length), L'\0');
  ::MultiByteToWideChar(CP_UTF8, 0, utf8, -1, wide.data(), length);
  wide.resize(static_cast<size_t>(length) - 1);
  return wide;
}

bool windows_open_path(char const *utf8_path, bool reveal_in_folder) {
  if (!utf8_path || !*utf8_path)
    return false;
  auto path = widen(utf8_path);
  if (path.empty())
    return false;

  HINSTANCE result;
  if (reveal_in_folder) {
    // Explorer selects the file in its folder.
    auto arguments = L"/select,\"" + path + L"\"";
    result = ::ShellExecuteW(nullptr, L"open", L"explorer.exe",
                             arguments.c_str(), nullptr, SW_SHOWNORMAL);
  } else {
    result = ::ShellExecuteW(nullptr, L"open", path.c_str(), nullptr, nullptr,
                             SW_SHOWNORMAL);
  }
  // Values above 32 mean it worked.
  return reinterpret_cast<INT_PTR>(result) > 32;
}

namespace {

// How many textures' handles are held: the compositor draws into a front
// buffer, a back buffer and a spare.
constexpr size_t kMaxHeldTextures = 6;

// Whether two handles are to the same object, which a duplicate is to what it
// is a duplicate of.
bool SameObject(HANDLE first, HANDLE second) {
  using CompareObjectHandlesFn = BOOL(WINAPI *)(HANDLE, HANDLE);
  static auto compare = reinterpret_cast<CompareObjectHandlesFn>(
      ::GetProcAddress(::GetModuleHandleW(L"kernelbase.dll"),
                       "CompareObjectHandles"));
  if (!compare)
    return false;
  return compare(first, second) != FALSE;
}

} // namespace

WindowsViewBackend::~WindowsViewBackend() {
  std::lock_guard lock(m_mutex);
  close_d3d_entries_locked();
}

void WindowsViewBackend::close_d3d_entries_locked() {
  for (auto &entry : m_d3d_entries) {
    if (entry.handle)
      ::CloseHandle(static_cast<HANDLE>(entry.handle));
  }
  m_d3d_entries.clear();
  m_current_d3d_serial = 0;
  m_d3d_width = 0;
  m_d3d_height = 0;
}

void WindowsViewBackend::on_bitmap_ready(AK::RefPtr<Gfx::Bitmap const> bitmap) {
  if (!bitmap)
    return;

  bool size_changed = false;
  {
    std::lock_guard lock(m_mutex);
    size_changed = (bitmap->width() != m_width || bitmap->height() != m_height);
    m_bitmap = std::move(bitmap);
    m_width = m_bitmap->width();
    m_height = m_bitmap->height();
    // A bitmap is the frame now, not the texture of an earlier one.
    m_current_d3d_serial = 0;
    ++m_frame_generation;
  }
  fire_frame_ready(size_changed);
}

void WindowsViewBackend::on_hardware_frame_ready(int width, int height) {
  bool size_changed = false;
  {
    std::lock_guard lock(m_mutex);
    size_changed = (width != m_width || height != m_height);
    m_width = width;
    m_height = height;
    if (m_bitmap && (m_bitmap->width() != width || m_bitmap->height() != height))
      m_bitmap = nullptr;
    ++m_frame_generation;
  }
  fire_frame_ready(size_changed);
}

bool WindowsViewBackend::on_d3d_frame_ready(void *source_handle, int width,
                                            int height,
                                            uint64_t buffer_address) {
  if (!source_handle || width <= 0 || height <= 0)
    return false;

  bool size_changed = false;
  {
    std::lock_guard lock(m_mutex);

    // The compositor draws into the same few textures in turn, so most frames
    // are in one that is held already.
    uint64_t serial = 0;
    for (auto const &entry : m_d3d_entries) {
      if (entry.address == buffer_address &&
          SameObject(static_cast<HANDLE>(entry.handle),
                     static_cast<HANDLE>(source_handle))) {
        serial = entry.serial;
        break;
      }
    }
    if (serial == 0) {
      HANDLE duplicate = nullptr;
      if (!::DuplicateHandle(::GetCurrentProcess(),
                             static_cast<HANDLE>(source_handle),
                             ::GetCurrentProcess(), &duplicate, 0, FALSE,
                             DUPLICATE_SAME_ACCESS))
        return false;
      serial = m_next_d3d_serial++;
      m_d3d_entries.push_back({buffer_address, duplicate, serial});
      if (m_d3d_entries.size() > kMaxHeldTextures) {
        ::CloseHandle(static_cast<HANDLE>(m_d3d_entries.front().handle));
        m_d3d_entries.erase(m_d3d_entries.begin());
      }
    }

    m_current_d3d_serial = serial;
    size_changed = (width != m_width || height != m_height);
    m_d3d_width = width;
    m_d3d_height = height;
    m_width = width;
    m_height = height;
    // Readers use the texture, and a bitmap of an earlier frame would only be
    // stale.
    m_bitmap = nullptr;
    ++m_frame_generation;
  }
  fire_frame_ready(size_changed);
  return true;
}

bool WindowsViewBackend::snapshot_d3d_frame(
    uint64_t known_buffer_id, WindowsD3DFrameSnapshot &out_snapshot) const {
  std::lock_guard lock(m_mutex);
  if (m_current_d3d_serial == 0 || m_d3d_width <= 0 || m_d3d_height <= 0)
    return false;

  void *held = nullptr;
  for (auto const &entry : m_d3d_entries) {
    if (entry.serial == m_current_d3d_serial) {
      held = entry.handle;
      break;
    }
  }
  if (!held)
    return false;

  out_snapshot.handle = nullptr;
  if (known_buffer_id != m_current_d3d_serial) {
    HANDLE duplicate = nullptr;
    if (!::DuplicateHandle(::GetCurrentProcess(), static_cast<HANDLE>(held),
                           ::GetCurrentProcess(), &duplicate, 0, FALSE,
                           DUPLICATE_SAME_ACCESS))
      return false;
    out_snapshot.handle = duplicate;
  }
  out_snapshot.width = m_d3d_width;
  out_snapshot.height = m_d3d_height;
  out_snapshot.buffer_id = m_current_d3d_serial;
  out_snapshot.generation = m_frame_generation;
  return true;
}

void *WindowsViewBackend::pixel_data() {
  std::lock_guard lock(m_mutex);
  if (!m_bitmap)
    return nullptr;
  return const_cast<uint8_t *>(m_bitmap->scanline_u8(0));
}

bool WindowsViewBackend::copy_pixels_into(uint8_t *out_buffer,
                                          size_t out_capacity, int &out_width,
                                          int &out_height) const {
  std::lock_guard lock(m_mutex);
  if (!m_bitmap || !out_buffer)
    return false;

  auto width = m_bitmap->width();
  auto height = m_bitmap->height();
  if (width <= 0 || height <= 0)
    return false;

  size_t row_bytes = static_cast<size_t>(width) * 4;
  size_t required = row_bytes * static_cast<size_t>(height);
  if (out_capacity < required)
    return false;

  auto src_pitch = static_cast<size_t>(m_bitmap->pitch());
  auto *src = m_bitmap->scanline_u8(0);
  for (int y = 0; y < height; ++y) {
    std::memcpy(out_buffer + (static_cast<size_t>(y) * row_bytes),
                src + (static_cast<size_t>(y) * src_pitch), row_bytes);
  }

  out_width = width;
  out_height = height;
  return true;
}

uint64_t WindowsViewBackend::frame_generation() const {
  std::lock_guard lock(m_mutex);
  return m_frame_generation;
}

bool WindowsViewBackend::snapshot_frame(FrameSnapshot &out_snapshot) const {
  std::lock_guard lock(m_mutex);
  if (!m_bitmap)
    return false;

  out_snapshot.bitmap = m_bitmap;
  out_snapshot.width = m_width;
  out_snapshot.height = m_height;
  out_snapshot.pitch = m_bitmap->pitch();
  out_snapshot.generation = m_frame_generation;
  return true;
}

int WindowsViewBackend::width() const {
  std::lock_guard lock(m_mutex);
  return m_width;
}

int WindowsViewBackend::height() const {
  std::lock_guard lock(m_mutex);
  return m_height;
}

#endif
