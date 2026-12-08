#include "my_application.h"

#include <errno.h>
#include <flutter_linux/flutter_linux.h>
#ifdef GDK_WINDOWING_X11
#include <gdk/gdkx.h>
#endif

#include "flutter/generated_plugin_registrant.h"

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

// The window title. The compositor or window manager shows it in the
// decoration it provides; the application itself draws no title strip.
#ifdef SHOSAI_PRODUCTION
static const char kWindowTitle[] = "Shōsai";
#else
static const char kWindowTitle[] = "Shōsai Dev";
#endif

// Called when first Flutter frame received.
static void first_frame_cb(MyApplication* self, FlView* view) {
  gtk_widget_show(gtk_widget_get_toplevel(GTK_WIDGET(view)));
}

// Returns whether the window is displayed through X11, where the window manager
// decorates the window.
static gboolean my_application_uses_x11(GtkWindow* window) {
#ifdef GDK_WINDOWING_X11
  return GDK_IS_X11_SCREEN(gtk_window_get_screen(window));
#else
  return FALSE;
#endif
}

// Implements GApplication::activate.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);
  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));

  // The application draws no title strip of its own: the library header is the
  // top of the window content. On Wayland a GTK client-side decoration would be
  // a second, redundant strip above it, so it stays off and the compositor's
  // decoration policy applies; moving, resizing and closing the window are the
  // compositor's own mechanisms, as they are for the Iced frontend. On X11 the
  // window manager decorates the window, and GTK only adds a client-side
  // decoration of its own when its decoration settings ask for one.
  if (!my_application_uses_x11(window)) {
    gtk_window_set_decorated(window, FALSE);
  }
  gtk_window_set_title(window, kWindowTitle);

  gtk_window_set_default_size(window, 1280, 720);

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(
      project, self->dart_entrypoint_arguments);

  FlView* view = fl_view_new(project);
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

// Implements GApplication::local_command_line.
static gboolean my_application_local_command_line(GApplication* application,
                                                  gchar*** arguments,
                                                  int* exit_status) {
  MyApplication* self = MY_APPLICATION(application);
  // Strip out the first argument as it is the binary name.
  self->dart_entrypoint_arguments = g_strdupv(*arguments + 1);

  if (!g_application_register(application, nullptr, nullptr)) {
    g_warning("[shosai.app] event=applicationRegistrationFailed");
    *exit_status = 1;
    return TRUE;
  }

#ifdef SHOSAI_PRODUCTION
  // path_provider prefers the GTK ID if its directory exists; otherwise it
  // may reuse an existing directory named for the executable. Never let the
  // production engine start if it could fall back to a development directory.
  const char* storage_roots[] = {g_get_user_data_dir(), g_get_user_cache_dir()};
  for (const char* root : storage_roots) {
    g_autofree char* path = g_build_filename(root, APPLICATION_ID, nullptr);
    if (g_mkdir_with_parents(path, 0700) != 0) {
      g_warning("[shosai.app] event=storageDirectoryCreationFailed errno=%d",
                errno);
      *exit_status = 1;
      return TRUE;
    }
  }
#endif
  g_application_activate(application);
  *exit_status = 0;

  return TRUE;
}

// Implements GApplication::startup.
static void my_application_startup(GApplication* application) {
  // MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application startup.

  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);
}

// Implements GApplication::shutdown.
static void my_application_shutdown(GApplication* application) {
  // MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application shutdown.

  G_APPLICATION_CLASS(my_application_parent_class)->shutdown(application);
}

// Implements GObject::dispose.
static void my_application_dispose(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
  G_OBJECT_CLASS(my_application_parent_class)->dispose(object);
}

static void my_application_class_init(MyApplicationClass* klass) {
  G_APPLICATION_CLASS(klass)->activate = my_application_activate;
  G_APPLICATION_CLASS(klass)->local_command_line =
      my_application_local_command_line;
  G_APPLICATION_CLASS(klass)->startup = my_application_startup;
  G_APPLICATION_CLASS(klass)->shutdown = my_application_shutdown;
  G_OBJECT_CLASS(klass)->dispose = my_application_dispose;
}

static void my_application_init(MyApplication* self) {}

MyApplication* my_application_new() {
  // Set the program name to the application ID, which helps various systems
  // like GTK and desktop environments map this running application to its
  // corresponding .desktop file. This ensures better integration by allowing
  // the application to be recognized beyond its binary name.
  g_set_prgname(APPLICATION_ID);

  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", APPLICATION_ID, "flags",
                                     G_APPLICATION_NON_UNIQUE, nullptr));
}
