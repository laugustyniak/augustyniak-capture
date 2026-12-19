#include "my_application.h"

#include <flutter_linux/flutter_linux.h>
#include <glib/gstdio.h>
#include <cerrno>
#include <csignal>
#include <unistd.h>
#ifdef GDK_WINDOWING_X11
#include <gdk/gdkx.h>
#endif
#ifdef GDK_WINDOWING_WAYLAND
#include <gdk/gdkwayland.h>
#endif

#include "flutter/generated_plugin_registrant.h"

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
  gchar* pending_startup_id;
  gint64 pending_startup_id_at;
  gboolean legacy_recording_shortcut_disabled;
  gint legacy_shortcut_watchdog_fd;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

static const gchar kMediaKeysSchema[] =
    "org.gnome.settings-daemon.plugins.media-keys";
static const gchar kCustomKeybindingSchema[] =
    "org.gnome.settings-daemon.plugins.media-keys.custom-keybinding";
static const gchar kLegacyRecordingShortcutPath[] =
    "/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/"
    "ai-augustyniak-capture-toggleRecording/";
static const gchar kLegacyRecordingShortcutUrl[] =
    "ai.augustyniak.capture://shortcut/toggleRecording";

static GSettings* settings_for(const gchar* schema_id, const gchar* path) {
  GSettingsSchemaSource* source = g_settings_schema_source_get_default();
  if (source == nullptr) return nullptr;
  g_autoptr(GSettingsSchema) schema =
      g_settings_schema_source_lookup(source, schema_id, TRUE);
  if (schema == nullptr) return nullptr;
  return g_settings_new_full(schema, nullptr, path);
}

static gchar* legacy_recording_shortcut_trigger() {
  g_autoptr(GSettings) media_keys = settings_for(kMediaKeysSchema, nullptr);
  if (media_keys == nullptr) return nullptr;
  g_auto(GStrv) paths =
      g_settings_get_strv(media_keys, "custom-keybindings");
  gboolean active = FALSE;
  for (gchar** path = paths; path != nullptr && *path != nullptr; ++path) {
    if (g_strcmp0(*path, kLegacyRecordingShortcutPath) == 0) {
      active = TRUE;
      break;
    }
  }
  if (!active) return nullptr;

  g_autoptr(GSettings) shortcut =
      settings_for(kCustomKeybindingSchema, kLegacyRecordingShortcutPath);
  if (shortcut == nullptr) return nullptr;
  g_autofree gchar* command = g_settings_get_string(shortcut, "command");
  if (command == nullptr ||
      g_strstr_len(command, -1, kLegacyRecordingShortcutUrl) == nullptr) {
    return nullptr;
  }
  g_autofree gchar* binding = g_settings_get_string(shortcut, "binding");
  guint keyval = 0;
  GdkModifierType modifiers = static_cast<GdkModifierType>(0);
  gtk_accelerator_parse(binding, &keyval, &modifiers);
  const gchar* key_name = gdk_keyval_name(keyval);
  if (keyval == 0 || key_name == nullptr) return nullptr;

  g_autoptr(GString) trigger = g_string_new(nullptr);
  if ((modifiers & GDK_CONTROL_MASK) != 0) g_string_append(trigger, "CTRL+");
  if ((modifiers & GDK_MOD1_MASK) != 0) g_string_append(trigger, "ALT+");
  if ((modifiers & GDK_SHIFT_MASK) != 0) g_string_append(trigger, "SHIFT+");
  if ((modifiers & (GDK_SUPER_MASK | GDK_META_MASK)) != 0) {
    g_string_append(trigger, "LOGO+");
  }
  g_string_append(trigger, key_name);
  return g_string_free(g_steal_pointer(&trigger), FALSE);
}

static gboolean update_legacy_recording_shortcut(gboolean enabled,
                                                  gboolean* mutated) {
  *mutated = FALSE;
  g_autoptr(GSettings) media_keys = settings_for(kMediaKeysSchema, nullptr);
  if (media_keys == nullptr) return FALSE;
  g_auto(GStrv) paths =
      g_settings_get_strv(media_keys, "custom-keybindings");
  gboolean contains_path = FALSE;
  for (gchar** path = paths; path != nullptr && *path != nullptr; ++path) {
    if (g_strcmp0(*path, kLegacyRecordingShortcutPath) == 0) {
      contains_path = TRUE;
      break;
    }
  }

  if (!enabled) {
    if (!contains_path) return TRUE;
    g_autoptr(GSettings) shortcut =
        settings_for(kCustomKeybindingSchema, kLegacyRecordingShortcutPath);
    if (shortcut == nullptr) return FALSE;
    g_autofree gchar* command = g_settings_get_string(shortcut, "command");
    if (command == nullptr ||
        g_strstr_len(command, -1, kLegacyRecordingShortcutUrl) == nullptr) {
      return FALSE;
    }
  } else if (contains_path) {
    return TRUE;
  }

  g_autoptr(GPtrArray) updated = g_ptr_array_new_with_free_func(g_free);
  for (gchar** path = paths; path != nullptr && *path != nullptr; ++path) {
    if (!enabled && g_strcmp0(*path, kLegacyRecordingShortcutPath) == 0) {
      continue;
    }
    g_ptr_array_add(updated, g_strdup(*path));
  }
  if (enabled) {
    g_ptr_array_add(updated, g_strdup(kLegacyRecordingShortcutPath));
  }
  g_ptr_array_add(updated, nullptr);

  const gboolean changed = g_settings_set_strv(
      media_keys, "custom-keybindings",
      const_cast<const gchar* const*>(
          reinterpret_cast<gchar**>(updated->pdata)));
  g_settings_sync();
  if (changed) *mutated = TRUE;
  return changed;
}

static void close_legacy_shortcut_watchdog(MyApplication* self) {
  if (self->legacy_shortcut_watchdog_fd < 0) return;
  close(self->legacy_shortcut_watchdog_fd);
  self->legacy_shortcut_watchdog_fd = -1;
}

static void cancel_legacy_shortcut_watchdog(MyApplication* self) {
  if (self->legacy_shortcut_watchdog_fd < 0) return;
  const gchar cancel = 'C';
  ssize_t written;
  do {
    written = write(self->legacy_shortcut_watchdog_fd, &cancel, 1);
  } while (written < 0 && errno == EINTR);
  close_legacy_shortcut_watchdog(self);
}

static gboolean start_legacy_shortcut_watchdog(MyApplication* self) {
  if (self->legacy_shortcut_watchdog_fd >= 0) return TRUE;
  g_autofree gchar* executable = g_file_read_link("/proc/self/exe", nullptr);
  if (executable == nullptr) return FALSE;
  gchar* arguments[] = {
      executable,
      const_cast<gchar*>("--restore-legacy-recording-shortcut-on-eof"),
      nullptr,
  };
  g_autoptr(GError) error = nullptr;
  if (!g_spawn_async_with_pipes(
          nullptr, arguments, nullptr, G_SPAWN_DEFAULT, nullptr, nullptr,
          nullptr, &self->legacy_shortcut_watchdog_fd, nullptr, nullptr,
          &error)) {
    self->legacy_shortcut_watchdog_fd = -1;
    return FALSE;
  }
  return TRUE;
}

static gboolean set_legacy_recording_shortcut_enabled(MyApplication* self,
                                                       gboolean enabled) {
  if (enabled && !self->legacy_recording_shortcut_disabled) return TRUE;
  if (!enabled && !start_legacy_shortcut_watchdog(self)) return FALSE;

  gboolean mutated = FALSE;
  const gboolean changed =
      update_legacy_recording_shortcut(enabled, &mutated);
  if (!changed) {
    if (!enabled) cancel_legacy_shortcut_watchdog(self);
    return FALSE;
  }
  if (enabled) {
    self->legacy_recording_shortcut_disabled = FALSE;
  } else if (mutated) {
    self->legacy_recording_shortcut_disabled = TRUE;
  }
  if (enabled || !mutated) cancel_legacy_shortcut_watchdog(self);
  return TRUE;
}

int run_legacy_recording_shortcut_watchdog() {
  // Survive whatever ends the app short of SIGKILL: a terminal hangup, a
  // signal to the process group, or `pkill augustyniak_capture`, which matches
  // this copy of the binary too. Dying alongside the app would leave the
  // user's GNOME binding removed with nothing to put it back.
  setsid();
  signal(SIGTERM, SIG_IGN);
  signal(SIGHUP, SIG_IGN);
  signal(SIGINT, SIG_IGN);
  gchar buffer[16];
  gboolean cancelled = FALSE;
  while (TRUE) {
    const ssize_t count = read(STDIN_FILENO, buffer, sizeof(buffer));
    if (count > 0) {
      cancelled = TRUE;
      continue;
    }
    if (count < 0 && errno == EINTR) continue;
    break;
  }
  if (cancelled) return 0;
  gboolean mutated = FALSE;
  return update_legacy_recording_shortcut(TRUE, &mutated) ? 0 : 1;
}

static void ensure_window_on_connected_monitor(GtkWindow* window) {
  GdkWindow* gdk_window = gtk_widget_get_window(GTK_WIDGET(window));
  if (gdk_window == nullptr) return;

  GdkDisplay* display = gdk_window_get_display(gdk_window);
  GdkRectangle frame;
  gdk_window_get_frame_extents(gdk_window, &frame);
  const int frame_center_x = frame.x + frame.width / 2;
  const int frame_center_y = frame.y + frame.height / 2;
  const int monitor_count = gdk_display_get_n_monitors(display);
  for (int index = 0; index < monitor_count; ++index) {
    GdkRectangle monitor_bounds;
    gdk_monitor_get_geometry(gdk_display_get_monitor(display, index),
                             &monitor_bounds);
    if (frame_center_x >= monitor_bounds.x &&
        frame_center_x < monitor_bounds.x + monitor_bounds.width &&
        frame_center_y >= monitor_bounds.y &&
        frame_center_y < monitor_bounds.y + monitor_bounds.height) {
      return;
    }
  }

  GdkMonitor* monitor = gdk_display_get_primary_monitor(display);
  if (monitor == nullptr && monitor_count > 0) {
    monitor = gdk_display_get_monitor(display, 0);
  }
  if (monitor == nullptr) return;

  GdkRectangle bounds;
  gdk_monitor_get_geometry(monitor, &bounds);
  gtk_window_move(window,
                  bounds.x + MAX(0, (bounds.width - frame.width) / 2),
                  bounds.y + MAX(0, (bounds.height - frame.height) / 2));
}

// Long enough for Dart to open the microphone and switch tabs after a press,
// short enough that a token unused by that press does not linger.
static const gint64 kStartupIdLifetimeUs = 10 * G_USEC_PER_SEC;

static void present_window_with_activation(MyApplication* self,
                                           GtkWindow* window) {
  // A token is meant for the press that brought it. One left over from a stop
  // or a note action, which never present, must not authorise a later and
  // unrelated raise.
  if (self->pending_startup_id != nullptr &&
      g_get_monotonic_time() - self->pending_startup_id_at >
          kStartupIdLifetimeUs) {
    g_clear_pointer(&self->pending_startup_id, g_free);
  }
  if (self->pending_startup_id != nullptr) {
    // GNOME passes its XDG activation token through GApplication platform
    // data under this legacy-compatible name. It must reach the window before
    // present, after the Dart side has switched to the recording screen.
    gtk_window_set_startup_id(window, self->pending_startup_id);
    g_clear_pointer(&self->pending_startup_id, g_free);
  }
  // The token must be attached before an unmapped/minimised window is mapped.
  gtk_window_deiconify(window);
  gtk_widget_show(GTK_WIDGET(window));
  ensure_window_on_connected_monitor(window);
  gtk_window_present(window);
}

static void window_method_cb(FlMethodChannel* channel, FlMethodCall* call,
                             gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  const gchar* method = fl_method_call_get_name(call);
  if (g_strcmp0(method, "legacyRecordingShortcutTrigger") == 0) {
    g_autofree gchar* trigger = legacy_recording_shortcut_trigger();
    g_autoptr(FlValue) result = trigger == nullptr
                                   ? fl_value_new_null()
                                   : fl_value_new_string(trigger);
    g_autoptr(FlMethodResponse) response =
        FL_METHOD_RESPONSE(fl_method_success_response_new(result));
    fl_method_call_respond(call, response, nullptr);
    return;
  }
  if (g_strcmp0(method, "setLegacyRecordingShortcutEnabled") == 0) {
    FlValue* args = fl_method_call_get_args(call);
    const gboolean valid =
        args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_BOOL;
    const gboolean changed =
        valid && set_legacy_recording_shortcut_enabled(
                     self, fl_value_get_bool(args));
    g_autoptr(FlValue) result = fl_value_new_bool(changed);
    g_autoptr(FlMethodResponse) response =
        FL_METHOD_RESPONSE(fl_method_success_response_new(result));
    fl_method_call_respond(call, response, nullptr);
    return;
  }
  if (g_strcmp0(method, "presentWithActivation") != 0) {
    g_autoptr(FlMethodResponse) response = FL_METHOD_RESPONSE(
        fl_method_not_implemented_response_new());
    fl_method_call_respond(call, response, nullptr);
    return;
  }

  FlValue* args = fl_method_call_get_args(call);
  if (args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_STRING) {
    const gchar* token = fl_value_get_string(args);
    if (token != nullptr && token[0] != '\0') {
      g_free(self->pending_startup_id);
      self->pending_startup_id = g_strdup(token);
      self->pending_startup_id_at = g_get_monotonic_time();
    }
  }

  GList* windows =
      gtk_application_get_windows(GTK_APPLICATION(self));
  const gboolean found = windows != nullptr;
  if (found) present_window_with_activation(self, GTK_WINDOW(windows->data));

  const gchar* backend = "other";
  if (found) {
    GdkDisplay* display = gtk_widget_get_display(GTK_WIDGET(windows->data));
#ifdef GDK_WINDOWING_WAYLAND
    if (GDK_IS_WAYLAND_DISPLAY(display)) backend = "wayland";
#endif
#ifdef GDK_WINDOWING_X11
    if (GDK_IS_X11_DISPLAY(display)) backend = "x11";
#endif
  }
  g_autoptr(FlValue) result = fl_value_new_string(backend);
  g_autoptr(FlMethodResponse) response =
      FL_METHOD_RESPONSE(fl_method_success_response_new(result));
  fl_method_call_respond(call, response, nullptr);
}

static void clipboard_method_cb(FlMethodChannel* channel, FlMethodCall* call,
                                gpointer user_data) {
  GtkClipboard* clipboard = gtk_clipboard_get(GDK_SELECTION_CLIPBOARD);
  const gchar* method = fl_method_call_get_name(call);
  g_autofree gchar* path = nullptr;

  if (g_strcmp0(method, "isClipboardSensitive") == 0) {
    // No freedesktop standard marks a clipboard entry secret. The one hint in
    // use is KDE's `x-kde-passwordManagerHint` target, which KeePassXC,
    // Bitwarden and Klipper itself honour; GNOME has nothing, so a copy from
    // a source that does not set it is observed as before (#302). Checking
    // for the target is one round trip to the selection owner, the same cost
    // `gtk_clipboard_wait_for_uris` already pays.
    gboolean sensitive = gtk_clipboard_wait_is_target_available(
        clipboard, gdk_atom_intern_static_string("x-kde-passwordManagerHint"));
    g_autoptr(FlValue) flag = fl_value_new_bool(sensitive);
    g_autoptr(FlMethodResponse) response =
        FL_METHOD_RESPONSE(fl_method_success_response_new(flag));
    fl_method_call_respond(call, response, nullptr);
    return;
  }

  if (g_strcmp0(method, "getPasteFile") == 0) {
    g_auto(GStrv) uris = gtk_clipboard_wait_for_uris(clipboard);
    if (uris != nullptr) {
      for (gchar** uri = uris; *uri != nullptr; ++uri) {
        path = g_filename_from_uri(*uri, nullptr, nullptr);
        if (path != nullptr) break;
      }
    }
  } else if (g_strcmp0(method, "getPasteImage") == 0) {
    g_autoptr(GdkPixbuf) image = gtk_clipboard_wait_for_image(clipboard);
    if (image != nullptr) {
      gint fd = g_file_open_tmp("augustyniak-paste-XXXXXX", &path, nullptr);
      if (fd >= 0) {
        close(fd);
        if (!gdk_pixbuf_save(image, path, "png", nullptr, nullptr)) {
          g_unlink(path);
          g_clear_pointer(&path, g_free);
        }
      }
    }
  } else {
    g_autoptr(FlMethodResponse) response = FL_METHOD_RESPONSE(
        fl_method_not_implemented_response_new());
    fl_method_call_respond(call, response, nullptr);
    return;
  }

  g_autoptr(FlValue) value = path == nullptr ? fl_value_new_null()
                                              : fl_value_new_string(path);
  g_autoptr(FlMethodResponse) response =
      FL_METHOD_RESPONSE(fl_method_success_response_new(value));
  fl_method_call_respond(call, response, nullptr);
}

// Called when first Flutter frame received.
static void first_frame_cb(MyApplication* self, FlView* view) {
  gtk_widget_show(gtk_widget_get_toplevel(GTK_WIDGET(view)));
}

// Implements GApplication::activate.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);

  GList* windows = gtk_application_get_windows(GTK_APPLICATION(application));
  if (windows) {
    present_window_with_activation(self, GTK_WINDOW(windows->data));
    return;
  }

  GtkWindow* window =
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
  GdkScreen* screen = gtk_window_get_screen(window);
  if (GDK_IS_X11_SCREEN(screen)) {
    const gchar* wm_name = gdk_x11_screen_get_window_manager_name(screen);
    if (g_strcmp0(wm_name, "GNOME Shell") != 0) {
      use_header_bar = FALSE;
    }
  }
#endif
  if (use_header_bar) {
    GtkHeaderBar* header_bar = GTK_HEADER_BAR(gtk_header_bar_new());
    gtk_widget_show(GTK_WIDGET(header_bar));
    gtk_header_bar_set_title(header_bar, "Augustyniak Capture");
    gtk_header_bar_set_show_close_button(header_bar, TRUE);
    gtk_window_set_titlebar(window, GTK_WIDGET(header_bar));
  } else {
    gtk_window_set_title(window, "Augustyniak Capture");
  }

  gtk_window_set_default_size(window, 1280, 720);

  // Window icon (_NET_WM_ICON on X11: alt-tab, title bars, taskbars outside
  // GNOME Shell). Load the bundled asset so a dev build gets the icon without
  // an installed hicolor entry; fall back to the themed name, which Wayland
  // compositors resolve via the desktop file anyway.
  g_autofree gchar* exe_path = g_file_read_link("/proc/self/exe", nullptr);
  gboolean icon_set = FALSE;
  if (exe_path != nullptr) {
    g_autofree gchar* exe_dir = g_path_get_dirname(exe_path);
    g_autofree gchar* icon_path =
        g_build_filename(exe_dir, "data", "flutter_assets", "assets", "icon",
                         "app_icon_1024.png", nullptr);
    // Scale down at load: GDK drops any icon whose _NET_WM_ICON X property
    // would be too large (256² ARGB already trips it, publishing an empty
    // property), so only the legacy WM_HINTS pixmap survives. 128 px fits.
    g_autoptr(GdkPixbuf) icon =
        gdk_pixbuf_new_from_file_at_size(icon_path, 128, 128, nullptr);
    if (icon != nullptr) {
      gtk_window_set_icon(window, icon);
      icon_set = TRUE;
    }
  }
  if (!icon_set) {
    gtk_window_set_icon_name(window, "ai.augustyniak.capture");
  }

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

  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  g_autoptr(FlMethodChannel) clipboard_channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)),
      "ai.augustyniak.capture/clipboard", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(clipboard_channel,
                                            clipboard_method_cb, nullptr,
                                            nullptr);
  g_autoptr(FlMethodChannel) window_channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)),
      "ai.augustyniak.capture/window", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(window_channel, window_method_cb,
                                            self, nullptr);

  gtk_widget_grab_focus(GTK_WIDGET(view));
}

// The URL a desktop environment opens to run a shortcut action
// (`ShortcutLink` on the Dart side). GNOME Wayland lets no client grab a key
// system-wide, so there the desktop owns the key and runs `xdg-open` on it.
static const gchar kShortcutUrlPrefix[] = "ai.augustyniak.capture://shortcut/";

static gboolean is_shortcut_argument(const gchar* argument) {
  return g_str_has_prefix(argument, kShortcutUrlPrefix);
}

// Removes every shortcut URL from `arguments[1..]`, in place. Used on a cold
// start: the URL already reaches Dart as an entrypoint argument, and leaving it
// in the command line too would replay it through `command-line` → `app_links`
// and run the action twice (a toggle that starts and immediately stops).
static void strip_shortcut_arguments(gchar** arguments) {
  gchar** out = arguments + 1;
  for (gchar** in = arguments + 1; *in != nullptr; ++in) {
    if (is_shortcut_argument(*in)) {
      g_free(*in);
    } else {
      *out++ = *in;
    }
  }
  *out = nullptr;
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

  gboolean has_shortcut = FALSE;
  for (gchar** argument = *arguments + 1; *argument != nullptr; ++argument) {
    if (is_shortcut_argument(*argument)) has_shortcut = TRUE;
  }
  const gboolean is_remote = g_application_get_is_remote(application);

  // A shortcut URL for a running instance must not activate it: `activate`
  // ends in `gtk_window_present`, which would raise the window before a
  // recording starts and on every stop. The URL still reaches the instance
  // through `command-line` below; the shortcut layer decides about the window.
  if (!(is_remote && has_shortcut)) {
    g_application_activate(application);
  }
  if (!is_remote && has_shortcut) strip_shortcut_arguments(*arguments);
  *exit_status = 0;

  return FALSE;
}

// Keep the desktop's activation token until Dart has started recording and
// switched the shell to its recording screen. GtkApplication normally consumes
// this data during immediate activation; shortcut URLs deliberately delay that
// activation so the microphone starts before a window-manager round trip.
static void my_application_before_emit(GApplication* application,
                                       GVariant* platform_data) {
  G_APPLICATION_CLASS(my_application_parent_class)
      ->before_emit(application, platform_data);

  MyApplication* self = MY_APPLICATION(application);
  g_clear_pointer(&self->pending_startup_id, g_free);
  g_autofree gchar* startup_id = nullptr;
  if (g_variant_lookup(platform_data, "desktop-startup-id", "s", &startup_id) ||
      g_variant_lookup(platform_data, "activation-token", "s", &startup_id)) {
    self->pending_startup_id = g_steal_pointer(&startup_id);
    self->pending_startup_id_at = g_get_monotonic_time();
  }
}

// Implements GApplication::startup.
static void my_application_startup(GApplication* application) {
  // MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application startup.

  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);
}

// Implements GApplication::shutdown.
static void my_application_shutdown(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);
  // Dart widget disposal cannot be awaited during process teardown. Restore
  // the URL binding synchronously here as a final cold-start guarantee.
  set_legacy_recording_shortcut_enabled(self, TRUE);

  G_APPLICATION_CLASS(my_application_parent_class)->shutdown(application);
}

// Implements GObject::dispose.
static void my_application_dispose(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  close_legacy_shortcut_watchdog(self);
  g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
  g_clear_pointer(&self->pending_startup_id, g_free);
  G_OBJECT_CLASS(my_application_parent_class)->dispose(object);
}

static void my_application_class_init(MyApplicationClass* klass) {
  G_APPLICATION_CLASS(klass)->activate = my_application_activate;
  G_APPLICATION_CLASS(klass)->local_command_line =
      my_application_local_command_line;
  G_APPLICATION_CLASS(klass)->before_emit = my_application_before_emit;
  G_APPLICATION_CLASS(klass)->startup = my_application_startup;
  G_APPLICATION_CLASS(klass)->shutdown = my_application_shutdown;
  G_OBJECT_CLASS(klass)->dispose = my_application_dispose;
}

static void my_application_init(MyApplication* self) {
  self->legacy_shortcut_watchdog_fd = -1;
}

MyApplication* my_application_new() {
  // Set the program name to the application ID, which helps various systems
  // like GTK and desktop environments map this running application to its
  // corresponding .desktop file. This ensures better integration by allowing
  // the application to be recognized beyond its binary name.
  g_set_prgname(APPLICATION_ID);

  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", APPLICATION_ID,
                                     "flags",
                                     G_APPLICATION_HANDLES_COMMAND_LINE |
                                         G_APPLICATION_HANDLES_OPEN,
                                     nullptr));
}
