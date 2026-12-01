#ifndef RUNNER_TAB_DRAG_H_
#define RUNNER_TAB_DRAG_H_

#include <cstdint>

// What dragging tabs between windows needs on Wayland, where an app can neither
// move its windows nor ask where the mouse is.
//
// While a tab is dragged, this holds a Wayland drag. That drag says which of
// the app's windows is under the mouse and where in it, and, through the
// xdg-toplevel-drag protocol, has the compositor carry a window along with the
// mouse. It decides nothing about tabs: that is TabDrag's job, in Dart, the
// same as on macOS.
//
// Dart calls these with dart:ffi, from
// lib/features/windows/linux/linux_tab_drag.dart. They have to be called on
// GTK's thread, which is the one Flutter runs Dart on. A window is a
// GtkWindow*.
//
// With RUBISCO_TAB_DRAG_LOG set in the environment, it prints what it asks for
// and what the compositor says, for finding out why a drag went wrong.

#define RUBISCO_EXPORT \
  extern "C" __attribute__((visibility("default"))) __attribute__((used))

// How the drag stands.
enum RubiscoTabDragPhase : int32_t {
  kRubiscoTabDragIdle = 0,
  kRubiscoTabDragDragging = 1,
  // The mouse button was let go.
  kRubiscoTabDragReleased = 2,
  // Escape, or the drag could not start or go on.
  kRubiscoTabDragCancelled = 3,
};

struct RubiscoTabDragState {
  int32_t phase;
  // Whether the compositor has begun the drag. Until it has, nothing below
  // says where the mouse is.
  int32_t begun;
  // The app's window under the mouse, leaving out the one being carried, or null
  // over none of them.
  void *window;
  // Where in what Flutter draws in that window.
  double x;
  double y;
};

// Gets ready, and says whether tabs can be dragged between windows here: on
// Wayland, with a compositor and a GTK that can carry a window. Has to be
// called before the mouse button goes down that a drag starts from.
RUBISCO_EXPORT bool rubisco_tab_drag_initialize();

// Starts a drag with the left button that is held down in [origin], which has to
// be the window with the keyboard. Says whether it asked for one.
RUBISCO_EXPORT bool rubisco_tab_drag_start(void *origin);

// Has [window] follow the mouse for the rest of the drag, holding it at
// [x_offset], [y_offset] from its top left corner. A window that is not on screen
// yet starts to follow as it appears. Asking again for the same window does
// nothing.
RUBISCO_EXPORT void rubisco_tab_drag_attach(void *window, int32_t x_offset,
                                            int32_t y_offset);

RUBISCO_EXPORT void rubisco_tab_drag_state(RubiscoTabDragState *state);

// Takes [window] off the screen by hiding it, which also stops it following the
// mouse. Says no, and leaves it be, for the window the drag that is on started
// from, which has to stay.
RUBISCO_EXPORT bool rubisco_tab_drag_hide(void *window);

// Shows a window that was hidden. It follows the mouse again once asked to.
RUBISCO_EXPORT void rubisco_tab_drag_show(void *window);

// Lets what is behind [window] show through where it draws nothing, which it has
// to have been set to do already.
RUBISCO_EXPORT void rubisco_tab_drag_see_through(void *window);

#endif  // RUNNER_TAB_DRAG_H_
