#include "my_application.h"

#include <algorithm>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#include <flutter_linux/flutter_linux.h>

#include "flutter/generated_plugin_registrant.h"

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
  // "yesplaymusic/window": settings the window needs from Dart.
  FlMethodChannel* window_channel;
  // "yesplaymusic/hotkeys": global hotkey channel (graceful no-op on Linux).
  FlMethodChannel* hotkey_channel;
  // "yesplaymusic/notifications": freedesktop D-Bus desktop notifications.
  FlMethodChannel* notification_channel;
  GDBusConnection* session_bus;
  guint32 notification_id;
  // Settings → "keep running after closing the window". Without a tray icon
  // to come back from, closing minimizes the window instead.
  gboolean keep_running;
};

static gint saved_width = 1440;
static gint saved_height = 900;
static gint saved_x = -1;
static gint saved_y = -1;
static gboolean saved_maximized = FALSE;
static guint _save_pending = 0;

static const gchar* kWindowStateFilename = "window_state.json";

static gchar* get_config_dir() {
  const gchar* xdg = g_getenv("XDG_CONFIG_HOME");
  if (xdg != nullptr && xdg[0] != '\0') {
    return g_strdup(xdg);
  }
  const gchar* home = g_getenv("HOME");
  if (home != nullptr && home[0] != '\0') {
    return g_build_path("/", home, ".config", nullptr);
  }
  return g_strdup(".config");
}

static gchar* get_window_state_path() {
  gchar* config_dir = get_config_dir();
  gchar* app_dir = g_build_filename(config_dir, "yesplaymusic", nullptr);
  g_free(config_dir);
  gchar* path = g_build_filename(app_dir, kWindowStateFilename, nullptr);
  g_free(app_dir);
  return path;
}

static gboolean read_json_int(const gchar* json, const gchar* key, gint* out) {
  gchar pattern[64];
  snprintf(pattern, sizeof(pattern), "\"%s\":", key);
  const gchar* found = strstr(json, pattern);
  if (found == nullptr) {
    return FALSE;
  }
  found += strlen(pattern);
  while (*found == ' ' || *found == '\t' || *found == '\n' || *found == '\r') {
    found++;
  }
  gchar* end = nullptr;
  long value = strtol(found, &end, 10);
  if (end == found) {
    return FALSE;
  }
  *out = static_cast<gint>(value);
  return TRUE;
}

static gboolean read_json_bool(const gchar* json, const gchar* key,
                               gboolean* out) {
  gchar pattern[64];
  snprintf(pattern, sizeof(pattern), "\"%s\":", key);
  const gchar* found = strstr(json, pattern);
  if (found == nullptr) {
    return FALSE;
  }
  found += strlen(pattern);
  while (*found == ' ' || *found == '\t' || *found == '\n' || *found == '\r') {
    found++;
  }
  if (strncmp(found, "true", 4) == 0) {
    *out = TRUE;
    return TRUE;
  }
  if (strncmp(found, "false", 5) == 0) {
    *out = FALSE;
    return TRUE;
  }
  return FALSE;
}

static void load_window_state() {
  gchar* path = get_window_state_path();
  FILE* file = fopen(path, "r");
  g_free(path);
  if (file == nullptr) {
    return;
  }
  fseek(file, 0, SEEK_END);
  long length = ftell(file);
  fseek(file, 0, SEEK_SET);
  if (length <= 0) {
    fclose(file);
    return;
  }
  gchar* json = static_cast<gchar*>(g_malloc(length + 1));
  size_t read = fread(json, 1, length, file);
  json[read] = '\0';
  fclose(file);

  gint width = 0;
  gint height = 0;
  gint x = 0;
  gint y = 0;
  gboolean maximized = FALSE;

  if (read_json_int(json, "width", &width) && width > 0) {
    saved_width = width;
  }
  if (read_json_int(json, "height", &height) && height > 0) {
    saved_height = height;
  }
  if (read_json_int(json, "x", &x)) {
    saved_x = x;
  }
  if (read_json_int(json, "y", &y)) {
    saved_y = y;
  }
  read_json_bool(json, "is_maximized", &maximized);
  saved_maximized = maximized;

  g_free(json);
}

static void save_window_state(GtkWindow* window) {
  gboolean maximized = gtk_window_is_maximized(window);

  gchar* path = get_window_state_path();
  gchar* config_dir = get_config_dir();
  gchar* app_dir = g_build_filename(config_dir, "yesplaymusic", nullptr);
  g_free(config_dir);
  g_mkdir_with_parents(app_dir, 0755);
  g_free(app_dir);

  FILE* file = fopen(path, "w");
  g_free(path);
  if (file == nullptr) {
    return;
  }
  fprintf(file, "{\n");
  if (maximized) {
    fprintf(file, "  \"width\": %d,\n", saved_width);
    fprintf(file, "  \"height\": %d,\n", saved_height);
    fprintf(file, "  \"x\": %d,\n", saved_x);
    fprintf(file, "  \"y\": %d,\n", saved_y);
    fprintf(file, "  \"is_maximized\": true\n");
  } else {
    gint width = 0;
    gint height = 0;
    gtk_window_get_size(window, &width, &height);

    gint x = 0;
    gint y = 0;
    gtk_window_get_position(window, &x, &y);

    saved_width = width;
    saved_height = height;
    saved_x = x;
    saved_y = y;

    fprintf(file, "  \"width\": %d,\n", width);
    fprintf(file, "  \"height\": %d,\n", height);
    fprintf(file, "  \"x\": %d,\n", x);
    fprintf(file, "  \"y\": %d,\n", y);
    fprintf(file, "  \"is_maximized\": false\n");
  }
  fprintf(file, "}\n");
  fclose(file);
}

static gboolean save_window_state_debounced(gpointer data) {
  _save_pending = 0;
  save_window_state(GTK_WINDOW(data));
  return G_SOURCE_REMOVE;
}

static gboolean on_configure_event(GtkWidget* widget, GdkEventConfigure* event) {
  if (gtk_window_is_maximized(GTK_WINDOW(widget))) {
    return FALSE;
  }
  if (_save_pending != 0) {
    g_source_remove(_save_pending);
  }
  _save_pending = g_timeout_add(500, save_window_state_debounced, widget);
  return FALSE;
}

static gboolean on_window_state_event(GtkWidget* widget,
                                      GdkEventWindowState* event) {
  save_window_state(GTK_WINDOW(widget));
  return FALSE;
}

static void on_window_destroy(GtkWidget* widget) {
  // Cancel any pending debounced save so its timer can't fire against this
  // now-freed widget (use-after-free) during shutdown.
  if (_save_pending != 0) {
    g_source_remove(_save_pending);
    _save_pending = 0;
  }
  save_window_state(GTK_WINDOW(widget));
}

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

// Called when first Flutter frame received.
static void first_frame_cb(MyApplication* self, FlView* view) {
  gtk_widget_show(gtk_widget_get_toplevel(GTK_WIDGET(view)));
}

static void window_method_cb(FlMethodChannel* channel, FlMethodCall* call,
                             gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  if (strcmp(fl_method_call_get_name(call), "prefs") != 0) {
    fl_method_call_respond_not_implemented(call, nullptr);
    return;
  }
  FlValue* args = fl_method_call_get_args(call);
  FlValue* keep = args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_MAP
                      ? fl_value_lookup_string(args, "keepRunning")
                      : nullptr;
  self->keep_running = keep != nullptr &&
                       fl_value_get_type(keep) == FL_VALUE_TYPE_BOOL &&
                       fl_value_get_bool(keep);
  fl_method_call_respond_success(call, nullptr, nullptr);
}

static void hotkey_method_cb(FlMethodChannel* channel, FlMethodCall* call,
                             gpointer user_data) {
  const gchar* method = fl_method_call_get_name(call);
  if (g_strcmp0(method, "register") == 0) {
    g_autoptr(FlValue) empty = fl_value_new_list();
    fl_method_call_respond_success(call, empty, nullptr);
  } else if (g_strcmp0(method, "unregisterAll") == 0) {
    fl_method_call_respond_success(call, nullptr, nullptr);
  } else {
    fl_method_call_respond_not_implemented(call, nullptr);
  }
}

static const gchar* lookup_string(FlValue* map, const gchar* key) {
  if (map == nullptr || fl_value_get_type(map) != FL_VALUE_TYPE_MAP) {
    return "";
  }
  FlValue* v = fl_value_lookup_string(map, key);
  if (v == nullptr || fl_value_get_type(v) != FL_VALUE_TYPE_STRING) {
    return "";
  }
  return fl_value_get_string(v);
}

static void notification_notify_cb(GObject* source, GAsyncResult* res,
                                   gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  g_autoptr(GVariant) reply = g_dbus_connection_call_finish(
      G_DBUS_CONNECTION(source), res, nullptr);
  if (reply != nullptr && g_variant_is_of_type(reply, G_VARIANT_TYPE("(u)"))) {
    guint32 id = 0;
    g_variant_get(reply, "(u)", &id);
    if (id != 0) self->notification_id = id;
  }
  g_object_unref(self);
}

static void notification_method_cb(FlMethodChannel* channel, FlMethodCall* call,
                                   gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  if (g_strcmp0(fl_method_call_get_name(call), "show") != 0) {
    fl_method_call_respond_not_implemented(call, nullptr);
    return;
  }
  FlValue* args = fl_method_call_get_args(call);
  const gchar* title = lookup_string(args, "title");
  if (title[0] != '\0') {
    const gchar* body = lookup_string(args, "body");
    const gchar* artwork = lookup_string(args, "artworkPath");
    const gchar* icon = artwork[0] != '\0' ? artwork : "yesplaymusic";
    if (self->session_bus == nullptr) {
      self->session_bus = g_bus_get_sync(G_BUS_TYPE_SESSION, nullptr, nullptr);
    }
    if (self->session_bus != nullptr) {
      GVariantBuilder actions;
      g_variant_builder_init(&actions, G_VARIANT_TYPE("as"));
      GVariantBuilder hints;
      g_variant_builder_init(&hints, G_VARIANT_TYPE("a{sv}"));
      g_variant_builder_add(&hints, "{sv}", "suppress-sound",
                            g_variant_new_boolean(TRUE));
      g_variant_builder_add(&hints, "{sv}", "transient",
                            g_variant_new_boolean(TRUE));
      g_variant_builder_add(&hints, "{sv}", "category",
                            g_variant_new_string("x-gnome.music"));
      g_dbus_connection_call(
          self->session_bus, "org.freedesktop.Notifications",
          "/org/freedesktop/Notifications", "org.freedesktop.Notifications",
          "Notify",
          g_variant_new("(susss@as@a{sv}i)", "YesPlayMusic",
                        self->notification_id, icon, title, body,
                        g_variant_builder_end(&actions),
                        g_variant_builder_end(&hints), -1),
          G_VARIANT_TYPE("(u)"), G_DBUS_CALL_FLAGS_NONE, 3000, nullptr,
          notification_notify_cb, g_object_ref(self));
    }
  }
  fl_method_call_respond_success(call, nullptr, nullptr);
}

static gboolean delete_event_cb(GtkWidget* window, GdkEvent* event,
                                MyApplication* self) {
  if (!self->keep_running) return FALSE;
  gtk_window_iconify(GTK_WINDOW(window));
  return TRUE;
}

// Implements GApplication::activate.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);

  // The UI is always dark, so ask the GTK theme for its dark variant too: the
  // titlebar and native dialogs (e.g. the folder picker) then match the app.
  g_object_set(gtk_settings_get_default(), "gtk-application-prefer-dark-theme",
               TRUE, nullptr);

  load_window_state();

  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));

  // Query the startup monitor's work area once: it caps the default/minimum
  // height on short displays and clamps a restored position on monitor change.
  GdkRectangle workarea = {0, 0, 0, 0};
  GdkDisplay* display = gdk_display_get_default();
  if (display != nullptr) {
    GdkMonitor* monitor = gdk_display_get_primary_monitor(display);
    if (monitor == nullptr) {
      monitor = gdk_display_get_monitor(display, 0);
    }
    if (monitor != nullptr) {
      gdk_monitor_get_workarea(monitor, &workarea);
    }
  }

  // The UI is designed for 1440 × 900, with a 1280 × 800 minimum. On shorter
  // displays cap the default (and minimum) height to the work area minus
  // decoration space, whose exact size is not known before the window is mapped.
  gint default_h = saved_height;
  GdkGeometry hints = {};
  hints.min_width = 1280;
  if (workarea.height > 0) {
    const gint max_client_h = std::max(1, workarea.height - 64);
    default_h = std::min(saved_height, max_client_h);
    hints.min_height = std::min(800, max_client_h);
  } else {
    hints.min_height = 800;
  }
  gtk_window_set_default_size(window, saved_width, default_h);
  gtk_window_set_geometry_hints(window, nullptr, &hints, GDK_HINT_MIN_SIZE);

  if (saved_x >= 0 && saved_y >= 0) {
    // Clamp the restored position to the current workarea so a window saved
    // on a since-disconnected external monitor doesn't open off-screen.
    gint clamped_w = saved_width;
    gint clamped_h = saved_height;
    if (workarea.width > 0 && clamped_w > workarea.width) {
      clamped_w = workarea.width;
    }
    if (workarea.height > 0 && clamped_h > workarea.height) {
      clamped_h = workarea.height;
    }
    gint clamped_x = saved_x;
    gint clamped_y = saved_y;
    if (workarea.width > 0) {
      if (clamped_x < workarea.x) clamped_x = workarea.x;
      if (clamped_x + clamped_w > workarea.x + workarea.width) {
        clamped_x = workarea.x + workarea.width - clamped_w;
      }
    }
    if (workarea.height > 0) {
      if (clamped_y < workarea.y) clamped_y = workarea.y;
      if (clamped_y + clamped_h > workarea.y + workarea.height) {
        clamped_y = workarea.y + workarea.height - clamped_h;
      }
    }
    gtk_window_move(window, clamped_x, clamped_y);
  }
  if (saved_maximized) {
    gtk_window_maximize(window);
  }

  // If you want to use a header bar, uncomment the following lines.
  // Header bars are commonly used in GNOME based desktop environments and
  // allow additional widgets to be added to the title bar.
  // See https://docs.gtk.org/gtk3/class.HeaderBar.html
  // GtkHeaderBar* header_bar = GTK_HEADER_BAR(gtk_header_bar_new());
  // gtk_widget_show(GTK_WIDGET(header_bar));
  // gtk_header_bar_set_show_close_button(header_bar, TRUE);
  // gtk_window_set_titlebar(window, GTK_WIDGET(header_bar));

  gtk_window_set_title(window, "YesPlayMusic");
  // 打包时图标装在 <可执行文件目录>/data/yesplaymusic.png；装进系统的话用主题图标
  g_autofree gchar* exe = g_file_read_link("/proc/self/exe", nullptr);
  g_autofree gchar* dir = exe ? g_path_get_dirname(exe) : nullptr;
  g_autofree gchar* icon =
      dir ? g_build_filename(dir, "data", "yesplaymusic.png", nullptr) : nullptr;
  if (icon == nullptr || !gtk_window_set_icon_from_file(window, icon, nullptr)) {
    gtk_window_set_icon_name(window, "yesplaymusic");
  }

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(
      project, self->dart_entrypoint_arguments);

  FlView* view = fl_view_new(project);
  GdkRGBA background_color;
  // Background defaults to black, override it here if necessary, e.g. #00000000
  // for transparent.
  gdk_rgba_parse(&background_color, "#0B0B0D");
  fl_view_set_background_color(view, &background_color);
  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));

  g_signal_connect(window, "configure-event", G_CALLBACK(on_configure_event),
                   nullptr);
  g_signal_connect(window, "window-state-event",
                   G_CALLBACK(on_window_state_event), nullptr);
  g_signal_connect(window, "destroy", G_CALLBACK(on_window_destroy), nullptr);

  // Show the window when Flutter renders.
  // Requires the view to be realized so we can start rendering.
  g_signal_connect_swapped(view, "first-frame", G_CALLBACK(first_frame_cb),
                           self);
  gtk_widget_realize(GTK_WIDGET(view));

  fl_register_plugins(FL_PLUGIN_REGISTRY(view));

  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  g_clear_object(&self->window_channel);
  self->window_channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)),
      "yesplaymusic/window", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(self->window_channel,
                                            window_method_cb, self, nullptr);
  g_clear_object(&self->notification_channel);
  self->notification_channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)),
      "yesplaymusic/notifications", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(
      self->notification_channel, notification_method_cb, self, nullptr);
  g_clear_object(&self->hotkey_channel);
  self->hotkey_channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)),
      "yesplaymusic/hotkeys", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(self->hotkey_channel,
                                            hotkey_method_cb, self, nullptr);
  g_signal_connect(window, "delete-event", G_CALLBACK(delete_event_cb), self);

  gtk_widget_grab_focus(GTK_WIDGET(view));
}

// Implements GApplication::local_command_line.
static gboolean my_application_local_command_line(GApplication* application,
                                                   gchar*** arguments,
                                                   int* exit_status) {
  MyApplication* self = MY_APPLICATION(application);
  // Strip out the first argument as it is the binary name.
  self->dart_entrypoint_arguments = g_strdupv(*arguments + 1);

  g_autoptr(GError) error = nullptr;
  if (!g_application_register(application, nullptr, &error)) {
    g_warning("Failed to register: %s", error->message);
    *exit_status = 1;
    return TRUE;
  }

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
  g_clear_object(&self->window_channel);
  g_clear_object(&self->hotkey_channel);
  g_clear_object(&self->notification_channel);
  g_clear_object(&self->session_bus);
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
