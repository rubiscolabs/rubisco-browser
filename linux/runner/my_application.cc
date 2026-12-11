#include "my_application.h"

#include <flutter_linux/flutter_linux.h>
#include <string.h>
#ifdef GDK_WINDOWING_X11
#include <gdk/gdkx.h>
#endif
#ifdef GDK_WINDOWING_WAYLAND
#include <gdk/gdkwayland.h>
#endif

#include "flutter/generated_plugin_registrant.h"

struct _MyApplication {
  GtkApplication parent_instance;
  char **dart_entrypoint_arguments;
  // Whether the first command line has been taken, and so the window made.
  gboolean activated;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

// ---------------------------------------------------------------------------
// Links
//
// The system opens a link with this app by starting it with the address, and
// the app is one instance: a second start hands its command line to the first
// and ends. Dart is given each address, once it is ready for them.
// ---------------------------------------------------------------------------

// Called, on GTK's thread, with an address that the receiver is to free.
typedef void (*RubiscoOpenUrlCallback)(char *url);

static RubiscoOpenUrlCallback g_open_url_callback = nullptr;
// Addresses that came before Dart could take them.
static GPtrArray *g_pending_urls = nullptr;

static void rubisco_deliver_url(const char *url) {
  if (g_open_url_callback) {
    g_open_url_callback(strdup(url));
    return;
  }
  if (g_pending_urls == nullptr)
    g_pending_urls = g_ptr_array_new_with_free_func(g_free);
  g_ptr_array_add(g_pending_urls, g_strdup(url));
}

// Dart gives its callback here, and from then on is told of addresses as they
// come.
extern "C" __attribute__((visibility("default"))) __attribute__((used)) void
rubisco_set_open_url_callback(RubiscoOpenUrlCallback callback) {
  g_open_url_callback = callback;
}

// The addresses that came before the callback was set, one to a line, which the
// caller frees; null if there are none.
extern "C" __attribute__((visibility("default"))) __attribute__((used)) char *
rubisco_take_pending_urls() {
  if (g_pending_urls == nullptr || g_pending_urls->len == 0)
    return nullptr;
  g_autoptr(GString) lines = g_string_new(nullptr);
  for (guint i = 0; i < g_pending_urls->len; i++) {
    g_string_append(lines, static_cast<const char *>(g_pending_urls->pdata[i]));
    g_string_append_c(lines, '\n');
  }
  g_ptr_array_set_size(g_pending_urls, 0);
  return strdup(lines->str);
}

// Tells a Wayland compositor that the app draws this window's title bar itself.
//
// KDE's compositor draws one of its own unless told otherwise, and GTK tells it
// by whether the window has GTK's header bar, not by whether it is decorated. A
// window of ours has neither, so Dart calls this for it, with its GtkWindow*,
// after realizing and before it is first shown. X11 needs only the window to be
// undecorated.
extern "C" __attribute__((visibility("default"))) __attribute__((used)) void
rubisco_draw_own_title_bar(GtkWindow *window) {
#ifdef GDK_WINDOWING_WAYLAND
  GdkWindow *gdk_window = gtk_widget_get_window(GTK_WIDGET(window));
  if (gdk_window != nullptr && GDK_IS_WAYLAND_WINDOW(gdk_window))
    gdk_wayland_window_announce_csd(gdk_window);
#else
  (void)window;
#endif
}

// What an argument of the command line points at: itself where it is an
// address, and the address of the file where it is a path.
static gchar *rubisco_uri_of_argument(GApplicationCommandLine *command_line,
                                      const gchar *argument) {
  if (argument[0] == '-')
    return nullptr;
  g_autofree gchar *scheme = g_uri_parse_scheme(argument);
  if (scheme != nullptr)
    return g_strdup(argument);
  g_autoptr(GFile) file =
      g_application_command_line_create_file_for_arg(command_line, argument);
  if (!g_file_query_exists(file, nullptr))
    return nullptr;
  return g_file_get_uri(file);
}

// Called when first Flutter frame received.
static void first_frame_cb(MyApplication *self, FlView *view) {
  // gtk_widget_realize(gtk_widget_get_toplevel(GTK_WIDGET(view)));
  gtk_widget_show(gtk_widget_get_toplevel(GTK_WIDGET(view)));
}

// Implements GApplication::activate.
static void my_application_activate(GApplication *application) {
  MyApplication *self = MY_APPLICATION(application);
  GtkWindow *window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));

  // Use a header bar when running in GNOME as this is the common style used
  // by applications and is the setup most users will be using (e.g. Ubuntu
  // desktop).
  // If running on X and not using GNOME then just use a traditional title bar
  // in case the window manager does more exotic layout, e.g. tiling.
  // If running on Wayland assume the header bar will work (may need changing
  // if future cases occur).
  gboolean use_header_bar = TRUE;
#ifdef GDK_WINDOWING_X11
  GdkScreen *screen = gtk_window_get_screen(window);
  if (GDK_IS_X11_SCREEN(screen)) {
    const gchar *wm_name = gdk_x11_screen_get_window_manager_name(screen);
    if (g_strcmp0(wm_name, "GNOME Shell") != 0) {
      use_header_bar = FALSE;
    }
  }
#endif
  // A phone (Rubisco OS's phone session says so in the environment) shows the
  // app full screen, with whatever decorations it has drawn by the system:
  // GTK's own title bar would only take room from the page.
  const gchar *form_factor = g_getenv("RUBISCO_FORM_FACTOR");
  if (form_factor != nullptr &&
      g_ascii_strcasecmp(form_factor, "mobile") == 0) {
    use_header_bar = FALSE;
    gtk_window_set_decorated(window, FALSE);
  }
  if (use_header_bar) {
    GtkHeaderBar *header_bar = GTK_HEADER_BAR(gtk_header_bar_new());
    gtk_widget_show(GTK_WIDGET(header_bar));
    gtk_header_bar_set_title(header_bar, "Rubisco Browser");
    gtk_header_bar_set_show_close_button(header_bar, TRUE);
    gtk_window_set_titlebar(window, GTK_WIDGET(header_bar));
  } else {
    gtk_window_set_title(window, "Rubisco Browser");
  }

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(
      project, self->dart_entrypoint_arguments);

  FlView *view = fl_view_new(project);
  GdkRGBA background_color;
  // Background defaults to black, override it here if necessary, e.g. #00000000
  // for transparent.
  gdk_rgba_parse(&background_color, "#000000");
  fl_view_set_background_color(view, &background_color);
  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));

  // Show the window when Flutter renders.
  // Requires the view to be realized so we can start rendering.
  g_signal_connect_swapped(view, "first-frame", G_CALLBACK(first_frame_cb),
                           self);
  gtk_widget_realize(GTK_WIDGET(view));

  fl_register_plugins(FL_PLUGIN_REGISTRY(view));

  gtk_widget_grab_focus(GTK_WIDGET(view));
}

// Implements GApplication::command_line, which the first start of the app and
// each later one come to, whichever process they were made in.
static gint my_application_command_line(GApplication *application,
                                        GApplicationCommandLine *command_line) {
  MyApplication *self = MY_APPLICATION(application);
  g_auto(GStrv) arguments =
      g_application_command_line_get_arguments(command_line, nullptr);

  // The addresses are Dart's to open, which it is given whether it is running
  // or not yet.
  for (gchar **argument = arguments + 1; *argument != nullptr; argument++) {
    g_autofree gchar *uri = rubisco_uri_of_argument(command_line, *argument);
    if (uri != nullptr)
      rubisco_deliver_url(uri);
  }

  if (!self->activated) {
    self->activated = TRUE;
    // Strip out the first argument as it is the binary name.
    self->dart_entrypoint_arguments = g_strdupv(arguments + 1);
    g_application_activate(application);
  } else {
    // Another start of the app: what is shown is brought forward.
    GList *windows = gtk_application_get_windows(GTK_APPLICATION(application));
    if (windows != nullptr)
      gtk_window_present(GTK_WINDOW(windows->data));
  }
  return 0;
}

// Implements GApplication::startup.
static void my_application_startup(GApplication *application) {
  // MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application startup.

  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);
}

// Implements GApplication::shutdown.
static void my_application_shutdown(GApplication *application) {
  // MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application shutdown.

  G_APPLICATION_CLASS(my_application_parent_class)->shutdown(application);
}

// Implements GObject::dispose.
static void my_application_dispose(GObject *object) {
  MyApplication *self = MY_APPLICATION(object);
  g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
  G_OBJECT_CLASS(my_application_parent_class)->dispose(object);
}

static void my_application_class_init(MyApplicationClass *klass) {
  G_APPLICATION_CLASS(klass)->activate = my_application_activate;
  G_APPLICATION_CLASS(klass)->command_line = my_application_command_line;
  G_APPLICATION_CLASS(klass)->startup = my_application_startup;
  G_APPLICATION_CLASS(klass)->shutdown = my_application_shutdown;
  G_OBJECT_CLASS(klass)->dispose = my_application_dispose;
}

static void my_application_init(MyApplication *self) {}

MyApplication *my_application_new() {
  // Set the program name to the application ID, which helps various systems
  // like GTK and desktop environments map this running application to its
  // corresponding .desktop file. This ensures better integration by allowing
  // the application to be recognized beyond its binary name.
  g_set_prgname(APPLICATION_ID);

  // One instance of the app opens every link, as a browser does. Set
  // RUBISCO_NEW_INSTANCE to start one of its own, as while developing it.
  int flags = G_APPLICATION_HANDLES_COMMAND_LINE;
  if (g_getenv("RUBISCO_NEW_INSTANCE") != nullptr)
    flags |= G_APPLICATION_NON_UNIQUE;

  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", APPLICATION_ID, "flags",
                                     static_cast<GApplicationFlags>(flags),
                                     nullptr));
}