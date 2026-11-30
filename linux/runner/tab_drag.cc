#include "tab_drag.h"

#include <gtk/gtk.h>

#ifdef GDK_WINDOWING_WAYLAND

#include <dlfcn.h>
#include <gdk/gdkwayland.h>
#include <linux/input-event-codes.h>
#include <unistd.h>
#include <wayland-client.h>

#include <cstring>

#include "xdg-toplevel-drag-v1-client-protocol.h"

// What this relies on in Mutter, GNOME's compositor, which shaped how it is
// written:
//
// - Of an app's wl_data_device objects, one hears about a drag, and a new one
//   takes the place of an older one unless the app has the keyboard, in which
//   case both stay. So one is made for the length of a drag, only while a window
//   of the app has the keyboard: GTK's keeps the clipboard, and this one gets
//   the drag. Made without the keyboard, it would cut GTK's off for good.
// - The drag ends if the surface it started from goes, and hiding a GTK window
//   destroys its surface. So the window a drag started from is never hidden
//   during it. (A window docked in another is made see-through instead.)
// - Attaching a second window while one is attached is a protocol error, which
//   ends the app. A window that is hidden or destroyed counts as detached.
// - Let go, the data source hears dnd_drop_performed. On Escape it does not.
// - Escape is handled as if there were always an icon, so there is always one,
//   with nothing to show.

namespace {

const char kMimeType[] = "application/x-rubisco-tab";
// How long a drag that was asked for may take to begin. Mutter ignores a
// request it does not accept, without saying so.
const guint kStartTimeoutMs = 1000;
const char kWatchedKey[] = "rubisco-tab-drag";

typedef struct xdg_toplevel *(*GetXdgToplevel)(GdkWindow *);

struct Wayland {
  bool ready = false;
  wl_display *display = nullptr;
  wl_seat *seat = nullptr;
  wl_data_device_manager *data_device_manager = nullptr;
  xdg_toplevel_drag_manager_v1 *drag_manager = nullptr;
  // A pointer of our own, beside GDK's, for the serial of the button press that
  // starting a drag takes.
  wl_pointer *pointer = nullptr;
  // New in a late GTK 3.24, so looked up rather than linked.
  GetXdgToplevel get_xdg_toplevel = nullptr;
};

struct Press {
  wl_surface *focus = nullptr;
  uint32_t serial = 0;
  bool down = false;
};

struct Drag {
  RubiscoTabDragPhase phase = kRubiscoTabDragIdle;
  // Whether the compositor has said anything of it, so that it has begun.
  bool begun = false;
  // Whether the source has been told the drag is over, after which its objects
  // may be destroyed.
  bool source_done = false;

  wl_data_device *device = nullptr;
  wl_data_source *source = nullptr;
  xdg_toplevel_drag_v1 *toplevel_drag = nullptr;
  wl_data_offer *offer = nullptr;
  wl_surface *icon = nullptr;

  GtkWindow *origin = nullptr;
  GtkWindow *attached = nullptr;
  // To be attached once it is on screen.
  GtkWindow *pending = nullptr;
  int32_t x_offset = 0;
  int32_t y_offset = 0;

  GtkWindow *hover = nullptr;
  // Where what Flutter draws starts in that window's surface.
  int hover_inset_x = 0;
  int hover_inset_y = 0;
  double x = 0;
  double y = 0;

  guint start_timeout = 0;
  guint cleanup_idle = 0;
};

Wayland wayland;
Press press;
Drag drag;

void remove_source(guint *id) {
  if (*id != 0) g_source_remove(*id);
  *id = 0;
}

// ---------------------------------------------------------------- the end

// Destroys what a finished drag was made of. Not from inside one of its events:
// those that follow in the same batch still arrive.
void clean_up() {
  remove_source(&drag.cleanup_idle);
  remove_source(&drag.start_timeout);

  if (drag.offer != nullptr) wl_data_offer_destroy(drag.offer);
  // The protocol does not allow destroying these while the drag may be going
  // on. If the compositor never said it ended, they are left behind.
  if (drag.source_done || !drag.begun) {
    if (drag.toplevel_drag != nullptr) {
      xdg_toplevel_drag_v1_destroy(drag.toplevel_drag);
    }
    if (drag.source != nullptr) wl_data_source_destroy(drag.source);
  }
  if (drag.device != nullptr) {
    if (wl_data_device_get_version(drag.device) >=
        WL_DATA_DEVICE_RELEASE_SINCE_VERSION) {
      wl_data_device_release(drag.device);
    } else {
      wl_data_device_destroy(drag.device);
    }
  }
  if (drag.icon != nullptr) wl_surface_destroy(drag.icon);

  RubiscoTabDragPhase phase = drag.phase;
  drag = Drag();
  // Kept until the next drag, for Dart to read.
  drag.phase = phase;
  wl_display_flush(wayland.display);
}

gboolean on_clean_up(gpointer) {
  drag.cleanup_idle = 0;
  clean_up();
  return G_SOURCE_REMOVE;
}

void end_drag(RubiscoTabDragPhase phase) {
  if (drag.phase != kRubiscoTabDragDragging) return;
  drag.phase = phase;
  drag.hover = nullptr;
  drag.pending = nullptr;
  press.down = false;
  if (drag.cleanup_idle == 0) drag.cleanup_idle = g_idle_add(on_clean_up, nullptr);
}

gboolean on_start_timeout(gpointer) {
  drag.start_timeout = 0;
  if (!drag.begun) end_drag(kRubiscoTabDragCancelled);
  return G_SOURCE_REMOVE;
}

// ---------------------------------------------------------------- windows

// The app's window at [address], if there still is one there.
GtkWindow *find_window(void *address) {
  GList *windows = gtk_window_list_toplevels();
  GtkWindow *found = nullptr;
  for (GList *item = windows; item != nullptr; item = item->next) {
    if (item->data == address) {
      found = GTK_WINDOW(item->data);
      break;
    }
  }
  g_list_free(windows);
  return found;
}

wl_surface *surface_of(GtkWindow *window) {
  GdkWindow *gdk_window = gtk_widget_get_window(GTK_WIDGET(window));
  if (gdk_window == nullptr || !GDK_IS_WAYLAND_WINDOW(gdk_window)) {
    return nullptr;
  }
  return gdk_wayland_window_get_wl_surface(gdk_window);
}

GtkWindow *window_of_surface(wl_surface *surface) {
  if (surface == nullptr) return nullptr;
  GList *windows = gtk_window_list_toplevels();
  GtkWindow *found = nullptr;
  for (GList *item = windows; item != nullptr; item = item->next) {
    if (surface_of(GTK_WINDOW(item->data)) == surface) {
      found = GTK_WINDOW(item->data);
      break;
    }
  }
  g_list_free(windows);
  return found;
}

// Attaches [drag.pending], if it is on screen far enough to be.
void attach_pending() {
  GtkWindow *window = drag.pending;
  if (drag.phase != kRubiscoTabDragDragging || window == nullptr ||
      !gtk_widget_get_mapped(GTK_WIDGET(window))) {
    return;
  }
  struct xdg_toplevel *toplevel =
      wayland.get_xdg_toplevel(gtk_widget_get_window(GTK_WIDGET(window)));
  if (toplevel == nullptr) return;

  if (drag.attached != nullptr) {
    // Hiding is what detaches, and would end the drag if the window is the one
    // it started from. Then the new window stays where it appears.
    if (drag.attached == drag.origin) {
      drag.pending = nullptr;
      return;
    }
    GtkWidget *previous = GTK_WIDGET(drag.attached);
    drag.attached = nullptr;
    gtk_widget_hide(previous);
    gtk_widget_show(previous);
  }

  drag.pending = nullptr;
  drag.attached = window;
  xdg_toplevel_drag_v1_attach(drag.toplevel_drag, toplevel, drag.x_offset,
                              drag.y_offset);
  wl_display_flush(wayland.display);
}

// Runs once GTK has put the window on screen: it has its xdg_toplevel by then,
// and has not drawn into it yet.
void on_window_map(GtkWidget *widget, gpointer) {
  if (GTK_WINDOW(widget) == drag.pending) attach_pending();
}

void on_window_unmap(GtkWidget *widget, gpointer) {
  GtkWindow *window = GTK_WINDOW(widget);
  if (window == drag.attached) drag.attached = nullptr;
  if (window == drag.origin) end_drag(kRubiscoTabDragCancelled);
}

void on_window_destroy(GtkWidget *widget, gpointer) {
  GtkWindow *window = GTK_WINDOW(widget);
  if (window == drag.attached) drag.attached = nullptr;
  if (window == drag.pending) drag.pending = nullptr;
  if (window == drag.hover) drag.hover = nullptr;
  if (window == drag.origin) {
    end_drag(kRubiscoTabDragCancelled);
    drag.origin = nullptr;
  }
}

void watch_window(GtkWindow *window) {
  if (g_object_get_data(G_OBJECT(window), kWatchedKey) != nullptr) return;
  g_object_set_data(G_OBJECT(window), kWatchedKey, window);
  g_signal_connect_after(window, "map", G_CALLBACK(on_window_map), nullptr);
  g_signal_connect(window, "unmap", G_CALLBACK(on_window_unmap), nullptr);
  g_signal_connect(window, "destroy", G_CALLBACK(on_window_destroy), nullptr);
}

// ---------------------------------------------------------------- the pointer

// A dispatcher rather than a listener: a listener has to name every event of the
// version GDK bound the seat at, which can be newer than the headers.
int dispatch_pointer(const void *, void *, uint32_t opcode,
                     const struct wl_message *, union wl_argument *args) {
  switch (opcode) {
    case 0:  // enter: serial, surface, x, y
      press.focus = reinterpret_cast<wl_surface *>(args[1].o);
      break;
    case 1:  // leave
      press.focus = nullptr;
      break;
    case 3: {  // button: serial, time, button, state
      if (args[2].u != BTN_LEFT) break;
      bool const pressed = args[3].u == WL_POINTER_BUTTON_STATE_PRESSED;
      // This pointer hears nothing of the button while a drag is on. If it does,
      // the button was let go before one began, or one ended without a word.
      // (Does nothing when no drag is thought to be on.)
      end_drag(!pressed && !drag.begun ? kRubiscoTabDragReleased
                                       : kRubiscoTabDragCancelled);
      // After that, which forgets the press.
      press.down = pressed;
      if (pressed) press.serial = args[0].u;
      break;
    }
  }
  return 0;
}

// ---------------------------------------------------------------- the drag

bool is_current(wl_data_device *device) {
  return device == drag.device && drag.phase == kRubiscoTabDragDragging;
}

void on_data_offer(void *, wl_data_device *, wl_data_offer *) {}

void on_enter(void *, wl_data_device *device, uint32_t serial,
              wl_surface *surface, wl_fixed_t x, wl_fixed_t y,
              wl_data_offer *offer) {
  if (!is_current(device)) {
    if (offer != nullptr) wl_data_offer_destroy(offer);
    return;
  }
  drag.begun = true;
  remove_source(&drag.start_timeout);

  if (drag.offer != nullptr && drag.offer != offer) {
    wl_data_offer_destroy(drag.offer);
  }
  drag.offer = offer;
  if (offer != nullptr) {
    wl_data_offer_accept(offer, serial, kMimeType);
    if (wl_data_offer_get_version(offer) >=
        WL_DATA_OFFER_SET_ACTIONS_SINCE_VERSION) {
      wl_data_offer_set_actions(offer, WL_DATA_DEVICE_MANAGER_DND_ACTION_MOVE,
                                WL_DATA_DEVICE_MANAGER_DND_ACTION_MOVE);
    }
  }

  drag.hover = window_of_surface(surface);
  drag.hover_inset_x = 0;
  drag.hover_inset_y = 0;
  if (drag.hover != nullptr) {
    GtkWidget *view = gtk_bin_get_child(GTK_BIN(drag.hover));
    if (view != nullptr) {
      gtk_widget_translate_coordinates(view, GTK_WIDGET(drag.hover), 0, 0,
                                       &drag.hover_inset_x,
                                       &drag.hover_inset_y);
    }
  }
  drag.x = wl_fixed_to_double(x) - drag.hover_inset_x;
  drag.y = wl_fixed_to_double(y) - drag.hover_inset_y;
}

void on_leave(void *, wl_data_device *device) {
  if (!is_current(device)) return;
  drag.hover = nullptr;
  if (drag.offer != nullptr) wl_data_offer_destroy(drag.offer);
  drag.offer = nullptr;
}

void on_motion(void *, wl_data_device *device, uint32_t, wl_fixed_t x,
               wl_fixed_t y) {
  if (!is_current(device)) return;
  drag.x = wl_fixed_to_double(x) - drag.hover_inset_x;
  drag.y = wl_fixed_to_double(y) - drag.hover_inset_y;
}

// The source hears that the button was let go, which is what counts. There is
// no data to take.
void on_drop(void *, wl_data_device *) {}

void on_selection(void *, wl_data_device *, wl_data_offer *offer) {
  // The clipboard is GTK's business.
  if (offer != nullptr) wl_data_offer_destroy(offer);
}

const wl_data_device_listener data_device_listener = {
    on_data_offer, on_enter, on_leave, on_motion, on_drop, on_selection,
};

void on_target(void *, wl_data_source *, const char *) {}

void on_send(void *, wl_data_source *, const char *, int32_t fd) { close(fd); }

void on_cancelled(void *, wl_data_source *source) {
  if (source != drag.source) return;
  drag.source_done = true;
  // Does nothing if the button was let go first.
  end_drag(kRubiscoTabDragCancelled);
}

void on_drop_performed(void *, wl_data_source *source) {
  if (source != drag.source) return;
  drag.source_done = true;
  end_drag(kRubiscoTabDragReleased);
}

void on_finished(void *, wl_data_source *) {}

void on_action(void *, wl_data_source *, uint32_t) {}

const wl_data_source_listener data_source_listener = {
    on_target,         on_send,     on_cancelled,
    on_drop_performed, on_finished, on_action,
};

// ---------------------------------------------------------------- setting up

void on_global(void *, wl_registry *registry, uint32_t name,
               const char *interface, uint32_t version) {
  if (strcmp(interface, wl_data_device_manager_interface.name) == 0) {
    // 3 is what says when a drag was let go.
    if (version < 3) return;
    wayland.data_device_manager = static_cast<wl_data_device_manager *>(
        wl_registry_bind(registry, name, &wl_data_device_manager_interface, 3));
  } else if (strcmp(interface, xdg_toplevel_drag_manager_v1_interface.name) ==
             0) {
    wayland.drag_manager = static_cast<xdg_toplevel_drag_manager_v1 *>(
        wl_registry_bind(registry, name,
                         &xdg_toplevel_drag_manager_v1_interface, 1));
  }
}

void on_global_remove(void *, wl_registry *, uint32_t) {}

const wl_registry_listener registry_listener = {on_global, on_global_remove};

// Binds what is needed, on a queue of its own so that waiting for it runs
// nothing of GDK's. What is bound then moves to the default queue, which GDK
// dispatches.
void bind_globals() {
  wl_event_queue *queue = wl_display_create_queue(wayland.display);
  void *wrapper = wl_proxy_create_wrapper(wayland.display);
  wl_proxy_set_queue(static_cast<wl_proxy *>(wrapper), queue);
  wl_registry *registry =
      wl_display_get_registry(static_cast<wl_display *>(wrapper));
  wl_proxy_wrapper_destroy(wrapper);

  wl_registry_add_listener(registry, &registry_listener, nullptr);
  wl_display_roundtrip_queue(wayland.display, queue);

  if (wayland.data_device_manager != nullptr) {
    wl_proxy_set_queue(
        reinterpret_cast<wl_proxy *>(wayland.data_device_manager), nullptr);
  }
  if (wayland.drag_manager != nullptr) {
    wl_proxy_set_queue(reinterpret_cast<wl_proxy *>(wayland.drag_manager),
                       nullptr);
  }
  wl_registry_destroy(registry);
  wl_event_queue_destroy(queue);
}

}  // namespace

bool rubisco_tab_drag_initialize() {
  if (wayland.ready) return true;

  GdkDisplay *display = gdk_display_get_default();
  if (display == nullptr || !GDK_IS_WAYLAND_DISPLAY(display)) return false;
  wayland.get_xdg_toplevel = reinterpret_cast<GetXdgToplevel>(
      dlsym(RTLD_DEFAULT, "gdk_wayland_window_get_xdg_toplevel"));
  if (wayland.get_xdg_toplevel == nullptr) return false;

  GdkSeat *seat = gdk_display_get_default_seat(display);
  if (seat == nullptr || gdk_seat_get_pointer(seat) == nullptr) return false;
  wayland.display = gdk_wayland_display_get_wl_display(display);
  wayland.seat = gdk_wayland_seat_get_wl_seat(seat);

  if (wayland.data_device_manager == nullptr ||
      wayland.drag_manager == nullptr) {
    bind_globals();
  }
  if (wayland.data_device_manager == nullptr ||
      wayland.drag_manager == nullptr) {
    return false;
  }

  wayland.pointer = wl_seat_get_pointer(wayland.seat);
  wl_proxy_add_dispatcher(reinterpret_cast<wl_proxy *>(wayland.pointer),
                          dispatch_pointer, nullptr, nullptr);
  wl_display_flush(wayland.display);
  wayland.ready = true;
  return true;
}

bool rubisco_tab_drag_start(void *address) {
  if (!wayland.ready || drag.phase == kRubiscoTabDragDragging) return false;
  // The last drag's leftovers, if they are still waiting to go.
  if (drag.cleanup_idle != 0) clean_up();

  GtkWindow *origin = find_window(address);
  // See the note at the top about the keyboard.
  if (origin == nullptr || !gtk_window_is_active(origin) || !press.down) {
    return false;
  }
  wl_surface *surface = surface_of(origin);
  if (surface == nullptr || surface != press.focus) return false;

  drag = Drag();
  drag.phase = kRubiscoTabDragDragging;
  drag.origin = origin;
  watch_window(origin);

  drag.device = wl_data_device_manager_get_data_device(
      wayland.data_device_manager, wayland.seat);
  wl_data_device_add_listener(drag.device, &data_device_listener, nullptr);
  drag.source = wl_data_device_manager_create_data_source(
      wayland.data_device_manager);
  wl_data_source_add_listener(drag.source, &data_source_listener, nullptr);
  wl_data_source_offer(drag.source, kMimeType);
  wl_data_source_set_actions(drag.source,
                             WL_DATA_DEVICE_MANAGER_DND_ACTION_MOVE);
  // Has to be made before the drag starts.
  drag.toplevel_drag = xdg_toplevel_drag_manager_v1_get_xdg_toplevel_drag(
      wayland.drag_manager, drag.source);
  drag.icon = wl_compositor_create_surface(
      gdk_wayland_display_get_wl_compositor(gdk_display_get_default()));
  wl_data_device_start_drag(drag.device, drag.source, surface, drag.icon,
                            press.serial);

  drag.start_timeout = g_timeout_add(kStartTimeoutMs, on_start_timeout, nullptr);
  wl_display_flush(wayland.display);
  return true;
}

void rubisco_tab_drag_attach(void *address, int32_t x_offset,
                             int32_t y_offset) {
  if (drag.phase != kRubiscoTabDragDragging) return;
  GtkWindow *window = find_window(address);
  if (window == nullptr || window == drag.attached) return;

  watch_window(window);
  drag.pending = window;
  drag.x_offset = x_offset;
  drag.y_offset = y_offset;
  attach_pending();
}

void rubisco_tab_drag_state(RubiscoTabDragState *state) {
  state->phase = drag.phase;
  state->begun = drag.begun ? 1 : 0;
  state->window = drag.hover;
  state->x = drag.x;
  state->y = drag.y;
}

#else  // GDK_WINDOWING_WAYLAND

bool rubisco_tab_drag_initialize() { return false; }

bool rubisco_tab_drag_start(void *) { return false; }

void rubisco_tab_drag_attach(void *, int32_t, int32_t) {}

void rubisco_tab_drag_state(RubiscoTabDragState *state) {
  *state = RubiscoTabDragState();
}

#endif  // GDK_WINDOWING_WAYLAND
