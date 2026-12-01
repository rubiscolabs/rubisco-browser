/*
 * Windows ViewBackend. Frames reach it in one of two forms:
 *
 *   - A Direct3D texture the compositor drew into, which has a Windows handle
 *     (DXGI_FORMAT_R8G8B8A8_UNORM, premultiplied alpha). The plugin opens it on
 *     the device Flutter draws with, so no pixel is copied by the CPU.
 *   - A bitmap in memory, for the machines where the compositor cannot make
 *     such textures. The plugin copies it into a texture of its own.
 *
 * It keeps duplicates of the handles of the last few textures, which are the
 * ones the compositor draws into in turn, so that a texture is not lost when the
 * compositor moves on to the next frame's, and tells them apart by a number
 * that is not reused.
 *
 * Thread safety: the frame functions and the readers may be called from
 * different threads, which m_mutex serialises. Callbacks are fired outside it.
 */

#pragma once

#ifdef _WIN32

#include "view_backend.h"

#include <cstddef>
#include <cstdint>
#include <mutex>
#include <vector>

// Opens a file with the program the user has for it, or shows it in Explorer.
// Returns whether the shell took it.
bool windows_open_path(char const *utf8_path, bool reveal_in_folder);

// The texture of the latest frame, as the plugin takes it.
struct WindowsD3DFrameSnapshot {
  // A handle the caller owns and closes, or null when the texture is the one
  // the caller named as already known.
  void *handle{nullptr};
  int width{0};
  int height{0};
  // Names the texture, which the compositor draws into again and again: it is
  // what a handle is cached by. No two textures have the same, as the
  // addresses of their buffers sometimes do.
  uint64_t buffer_id{0};
  uint64_t generation{0};
};

class WindowsViewBackend final : public ViewBackend {
public:
  WindowsViewBackend() = default;
  ~WindowsViewBackend() override;

  // ViewBackend overrides
  void on_bitmap_ready(AK::RefPtr<Gfx::Bitmap const> bitmap) override;
  void on_hardware_frame_ready(int width, int height) override;
  void *pixel_data() override;
  bool copy_pixels_into(uint8_t *out_buffer, size_t out_capacity,
                        int &out_width, int &out_height) const override;
  uint64_t frame_generation() const override;
  bool snapshot_frame(FrameSnapshot &out_snapshot) const override;
  int width() const override;
  int height() const override;

  // Takes a frame that is a Direct3D texture. [source_handle] stays the
  // caller's, and [buffer_address] is where the buffer it came from is, which
  // says the same of two frames only along with the handle. Returns false when
  // the handle could not be kept, and the frame is then not announced.
  bool on_d3d_frame_ready(void *source_handle, int width, int height,
                          uint64_t buffer_address);

  // The latest frame's texture, if it is one. Gives a handle only when
  // [known_buffer_id] is not the texture's.
  bool snapshot_d3d_frame(uint64_t known_buffer_id,
                          WindowsD3DFrameSnapshot &out_snapshot) const;

private:
  struct D3DEntry {
    uint64_t address{0};
    void *handle{nullptr};
    uint64_t serial{0};
  };

  void close_d3d_entries_locked();

  mutable std::mutex m_mutex;
  AK::RefPtr<Gfx::Bitmap const> m_bitmap;
  int m_width{800};
  int m_height{600};
  uint64_t m_frame_generation{0};

  std::vector<D3DEntry> m_d3d_entries;
  uint64_t m_next_d3d_serial{1};
  // 0 while the latest frame is not a texture.
  uint64_t m_current_d3d_serial{0};
  int m_d3d_width{0};
  int m_d3d_height{0};
};

#endif
