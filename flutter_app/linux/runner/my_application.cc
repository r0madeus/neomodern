#include "my_application.h"

#include <clocale>
#include <cstdlib>
#include <cstring>
#include <flutter_linux/flutter_linux.h>

#include "flutter/generated_plugin_registrant.h"
#include "status_notifier_item.h"

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
  GtkWindow* window;
  FlMethodChannel* tray_channel;
  SniTray* sni_tray;
G_GNUC_BEGIN_IGNORE_DEPRECATIONS
  GtkStatusIcon* tray_icon;
G_GNUC_END_IGNORE_DEPRECATIONS
  gboolean close_to_tray;
  gboolean force_quit;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

static void notify_window_visibility(MyApplication* self, gboolean visible) {
  if (self->tray_channel == nullptr) return;
  g_autoptr(FlValue) arg = fl_value_new_bool(visible);
  fl_method_channel_invoke_method(self->tray_channel,
                                  "onWindowVisibilityChanged", arg, nullptr,
                                  nullptr, nullptr);
}

static void restore_window(MyApplication* self) {
  if (self->window == nullptr) return;
  gtk_widget_show(GTK_WIDGET(self->window));
  gtk_window_present(self->window);
  // Nudge GTK/Wayland to re-allocate the Flutter subsurface after hide/show.
  gtk_widget_queue_resize(GTK_WIDGET(self->window));
  notify_window_visibility(self, TRUE);
}

static void invoke_tray_action(MyApplication* self, const char* action) {
  if (self->tray_channel == nullptr) return;
  g_autoptr(FlValue) arg = fl_value_new_string(action);
  fl_method_channel_invoke_method(self->tray_channel, "onTrayAction", arg,
                                  nullptr, nullptr, nullptr);
}

static void on_window_destroy(GtkWidget* widget, gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  if (GTK_WIDGET(self->window) == widget) {
    self->window = nullptr;
  }
}

static void quit_from_tray(MyApplication* self) {
  self->force_quit = TRUE;
  if (self->window != nullptr) {
    GtkWidget* window = GTK_WIDGET(self->window);
    self->window = nullptr;
    gtk_widget_destroy(window);
  }
  g_application_quit(G_APPLICATION(self));
}

static void on_tray_show(GtkMenuItem* item, gpointer user_data) {
  restore_window(MY_APPLICATION(user_data));
}

static void on_tray_play_pause(GtkMenuItem* item, gpointer user_data) {
  invoke_tray_action(MY_APPLICATION(user_data), "playPause");
}

static void on_tray_next(GtkMenuItem* item, gpointer user_data) {
  invoke_tray_action(MY_APPLICATION(user_data), "next");
}

static void on_tray_quit(GtkMenuItem* item, gpointer user_data) {
  quit_from_tray(MY_APPLICATION(user_data));
}

G_GNUC_BEGIN_IGNORE_DEPRECATIONS
static void on_tray_activate(GtkStatusIcon* icon, gpointer user_data) {
  restore_window(MY_APPLICATION(user_data));
}

static void on_tray_popup(GtkStatusIcon* icon, guint button, guint activate_time,
                          gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  GtkWidget* menu = gtk_menu_new();

  GtkWidget* show_item = gtk_menu_item_new_with_label("Show NeoModern");
  g_signal_connect(show_item, "activate", G_CALLBACK(on_tray_show), self);
  gtk_menu_shell_append(GTK_MENU_SHELL(menu), show_item);

  gtk_menu_shell_append(GTK_MENU_SHELL(menu), gtk_separator_menu_item_new());

  GtkWidget* play_item = gtk_menu_item_new_with_label("Play / Pause");
  g_signal_connect(play_item, "activate", G_CALLBACK(on_tray_play_pause), self);
  gtk_menu_shell_append(GTK_MENU_SHELL(menu), play_item);

  GtkWidget* next_item = gtk_menu_item_new_with_label("Next Track");
  g_signal_connect(next_item, "activate", G_CALLBACK(on_tray_next), self);
  gtk_menu_shell_append(GTK_MENU_SHELL(menu), next_item);

  gtk_menu_shell_append(GTK_MENU_SHELL(menu), gtk_separator_menu_item_new());

  GtkWidget* quit_item = gtk_menu_item_new_with_label("Quit");
  g_signal_connect(quit_item, "activate", G_CALLBACK(on_tray_quit), self);
  gtk_menu_shell_append(GTK_MENU_SHELL(menu), quit_item);

  gtk_widget_show_all(menu);
  gtk_menu_popup_at_pointer(GTK_MENU(menu), nullptr);
}

static void ensure_tray_icon(MyApplication* self) {
  if (self->sni_tray != nullptr && self->sni_tray->registered()) {
    return;
  }
  if (self->sni_tray != nullptr) {
    delete self->sni_tray;
    self->sni_tray = nullptr;
  }

  // Prefer StatusNotifierItem: works on Wayland (KDE, GNOME with the
  // AppIndicator extension) and inside Flatpak.
  SniTray::Callbacks callbacks;
  callbacks.on_activate = [self]() { restore_window(self); };
  callbacks.on_play_pause = [self]() { invoke_tray_action(self, "playPause"); };
  callbacks.on_next = [self]() { invoke_tray_action(self, "next"); };
  callbacks.on_quit = [self]() { quit_from_tray(self); };
  const gchar* tray_icon_name = APPLICATION_ID;
  GtkIconTheme* icon_theme = gtk_icon_theme_get_default();
  if (icon_theme == nullptr ||
      !gtk_icon_theme_has_icon(icon_theme, tray_icon_name)) {
    tray_icon_name = "audio-x-generic";
  }
  self->sni_tray = new SniTray(APPLICATION_ID, "NeoModern", tray_icon_name,
                               callbacks);
  if (self->sni_tray->Register()) {
    return;
  }
  delete self->sni_tray;
  self->sni_tray = nullptr;

  // Legacy XEmbed fallback for X11 sessions without a StatusNotifier host.
  if (self->tray_icon != nullptr) {
    gtk_status_icon_set_visible(self->tray_icon, TRUE);
    return;
  }
  self->tray_icon = gtk_status_icon_new_from_icon_name("audio-x-generic");
  gtk_status_icon_set_tooltip_text(self->tray_icon, "NeoModern");
  g_signal_connect(self->tray_icon, "activate", G_CALLBACK(on_tray_activate),
                   self);
  g_signal_connect(self->tray_icon, "popup-menu", G_CALLBACK(on_tray_popup),
                   self);
  gtk_status_icon_set_visible(self->tray_icon, TRUE);
}

static void hide_tray_icon(MyApplication* self) {
  if (self->sni_tray != nullptr) {
    delete self->sni_tray;
    self->sni_tray = nullptr;
  }
  if (self->tray_icon != nullptr) {
    gtk_status_icon_set_visible(self->tray_icon, FALSE);
  }
}
G_GNUC_END_IGNORE_DEPRECATIONS

static gboolean tray_is_available(MyApplication* self) {
  if (self->sni_tray != nullptr && self->sni_tray->registered()) {
    return TRUE;
  }
G_GNUC_BEGIN_IGNORE_DEPRECATIONS
  if (self->tray_icon != nullptr &&
      gtk_status_icon_is_embedded(self->tray_icon)) {
    return TRUE;
  }
G_GNUC_END_IGNORE_DEPRECATIONS
  return FALSE;
}

static void install_window_css() {
  GtkCssProvider* provider = gtk_css_provider_new();
  gtk_css_provider_load_from_data(
      provider,
      "headerbar.neomodern-titlebar {"
      "  background-image: none;"
      "  background-color: #09090B;"
      "  border-bottom: 1px solid #27272C;"
      "  box-shadow: none;"
      "  min-height: 34px;"
      "  padding: 0 6px;"
      "}"
      "headerbar.neomodern-titlebar:backdrop {"
      "  background-color: #09090B;"
      "}"
      "headerbar.neomodern-titlebar label.neomodern-title {"
      "  color: #FAFAFA;"
      "  font-size: 13px;"
      "  font-weight: 600;"
      "}"
      "headerbar.neomodern-titlebar label.neomodern-title-rec {"
      "  color: #E5484D;"
      "  font-size: 8px;"
      "}"
      "headerbar.neomodern-titlebar button.titlebutton {"
      "  background-image: none;"
      "  background-color: transparent;"
      "  border: none;"
      "  box-shadow: none;"
      "  min-width: 26px;"
      "  min-height: 26px;"
      "  margin: 0 2px;"
      "  padding: 0;"
      "  border-radius: 4px;"
      "  color: #FAFAFA;"
      "}"
      "headerbar.neomodern-titlebar button.titlebutton:hover {"
      "  background-color: #18181D;"
      "}"
      "headerbar.neomodern-titlebar button.titlebutton.close:hover {"
      "  background-color: #E5484D;"
      "  color: #FAFAFA;"
      "}",
      -1, nullptr);
  gtk_style_context_add_provider_for_screen(
      gdk_screen_get_default(), GTK_STYLE_PROVIDER(provider),
      GTK_STYLE_PROVIDER_PRIORITY_APPLICATION);
  g_object_unref(provider);
}

// A native GTK header bar keeps window dragging, snapping and edge resize on
// GNOME/Wayland, while the CSS above matches the app's Monochrome + REC
// canvas instead of the stock grey GTK title bar.
static void attach_titlebar(GtkWindow* window) {
  GtkWidget* header = gtk_header_bar_new();
  gtk_header_bar_set_show_close_button(GTK_HEADER_BAR(header), TRUE);
  gtk_header_bar_set_decoration_layout(GTK_HEADER_BAR(header),
                                       ":minimize,maximize,close");
  gtk_style_context_add_class(gtk_widget_get_style_context(header),
                              "neomodern-titlebar");

  GtkWidget* title_box = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 7);
  gtk_widget_set_valign(title_box, GTK_ALIGN_CENTER);
  GtkWidget* rec = gtk_label_new("\u25cf");
  gtk_style_context_add_class(gtk_widget_get_style_context(rec),
                              "neomodern-title-rec");
  GtkWidget* title = gtk_label_new("NeoModern");
  gtk_style_context_add_class(gtk_widget_get_style_context(title),
                              "neomodern-title");
  gtk_box_pack_start(GTK_BOX(title_box), rec, FALSE, FALSE, 0);
  gtk_box_pack_start(GTK_BOX(title_box), title, FALSE, FALSE, 0);
  gtk_widget_show_all(title_box);
  gtk_header_bar_set_custom_title(GTK_HEADER_BAR(header), title_box);
  gtk_widget_show_all(header);
  gtk_window_set_titlebar(window, header);
}

static gboolean on_window_delete_event(GtkWidget* widget, GdkEvent* event,
                                       gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  if (self->close_to_tray && !self->force_quit) {
    ensure_tray_icon(self);
    // Never hide the window into an unreachable background process unless a
    // visible tray host accepted the item.
    if (tray_is_available(self)) {
      notify_window_visibility(self, FALSE);
      gtk_widget_hide(widget);
      return TRUE;
    }
  }
  return FALSE;
}

static void tray_method_call_cb(FlMethodChannel* channel,
                                FlMethodCall* method_call, gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  const gchar* method = fl_method_call_get_name(method_call);
  g_autoptr(FlMethodResponse) response = nullptr;

  if (strcmp(method, "setCloseToTray") == 0) {
    FlValue* args = fl_method_call_get_args(method_call);
    if (args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_MAP) {
      FlValue* val = fl_value_lookup_string(args, "enabled");
      if (val != nullptr && fl_value_get_type(val) == FL_VALUE_TYPE_BOOL) {
        self->close_to_tray = fl_value_get_bool(val);
        if (self->close_to_tray) {
          ensure_tray_icon(self);
        } else {
          hide_tray_icon(self);
        }
      }
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (strcmp(method, "quit") == 0) {
    self->force_quit = TRUE;
    hide_tray_icon(self);
    if (self->window != nullptr) {
      gtk_widget_destroy(GTK_WIDGET(self->window));
    }
    g_application_quit(G_APPLICATION(self));
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }

  fl_method_call_respond(method_call, response, nullptr);
}

// Called when first Flutter frame received.
static void first_frame_cb(MyApplication* self, FlView* view) {
  gtk_widget_show(gtk_widget_get_toplevel(GTK_WIDGET(view)));
}

// Implements GApplication::activate.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);

  if (self->window != nullptr) {
    restore_window(self);
    return;
  }

  GtkWindow* existing =
      gtk_application_get_active_window(GTK_APPLICATION(application));
  if (existing != nullptr) {
    gtk_window_present(existing);
    return;
  }

  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));
  self->window = window;
  gtk_window_set_default_size(window, 1280, 720);
  gtk_window_set_title(window, "NeoModern");
  gtk_window_set_icon_name(window, "neomodern");
  attach_titlebar(window);
  g_signal_connect(window, "delete-event", G_CALLBACK(on_window_delete_event),
                   self);
  g_signal_connect(window, "destroy", G_CALLBACK(on_window_destroy), self);

  // GTK sets LC_ALL from the user's locale during init, which breaks libmpv
  // ("Non-C locale detected"). Keep LC_NUMERIC pinned to "C".
  std::setlocale(LC_NUMERIC, "C");

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(
      project, self->dart_entrypoint_arguments);
  // Flutter 3.50's Linux Impeller (OpenGLESSDF) backend renders a solid black
  // surface on Wayland/Mesa in release builds (FLUTTER_ENGINE_SWITCHES is
  // ignored in AOT release mode). Use the official FlDartProject API to default
  // to Skia OpenGL unless the caller opts in via NEOMODERN_ENABLE_IMPELLER=1.
  const char* enable_impeller = std::getenv("NEOMODERN_ENABLE_IMPELLER");
  const gboolean use_impeller =
      enable_impeller != nullptr && std::strcmp(enable_impeller, "1") == 0;
  fl_dart_project_set_enable_impeller(project, use_impeller);

  FlView* view = fl_view_new(project);
  GdkRGBA background_color;
  // Match Monochrome + REC dark canvas so startup never flashes pure black.
  gdk_rgba_parse(&background_color, "#09090B");
  fl_view_set_background_color(view, &background_color);
  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));

  // Show the toplevel window before Flutter attaches its Wayland subsurface so
  // scale factor and surface mapping stay valid on GNOME/Wayland compositors.
  gtk_widget_show(GTK_WIDGET(window));
  g_signal_connect_swapped(view, "first-frame", G_CALLBACK(first_frame_cb),
                           self);
  gtk_widget_realize(GTK_WIDGET(view));

  fl_register_plugins(FL_PLUGIN_REGISTRY(view));

  FlEngine* engine = fl_view_get_engine(view);
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  self->tray_channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(engine),
      "io.github.r0madeus.neomodern/desktop_tray", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(
      self->tray_channel, tray_method_call_cb, self, nullptr);
  if (self->close_to_tray) {
    ensure_tray_icon(self);
  }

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
  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);

  // Restore C numeric locale after GTK's setlocale(LC_ALL, "") so libmpv can
  // initialize on non-C Linux desktops (en_US.UTF-8, tr_TR.UTF-8, etc.).
  std::setlocale(LC_NUMERIC, "C");

  install_window_css();
  GtkSettings* settings = gtk_settings_get_default();
  if (settings != nullptr) {
    g_object_set(settings, "gtk-application-prefer-dark-theme", TRUE, nullptr);
  }
}

// Implements GApplication::shutdown.
static void my_application_shutdown(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);
  hide_tray_icon(self);
  G_APPLICATION_CLASS(my_application_parent_class)->shutdown(application);
}

// Implements GObject::dispose.
static void my_application_dispose(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
  g_clear_object(&self->tray_channel);
  if (self->sni_tray != nullptr) {
    delete self->sni_tray;
    self->sni_tray = nullptr;
  }
  g_clear_object(&self->tray_icon);
  self->window = nullptr;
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

static void my_application_init(MyApplication* self) {
  self->window = nullptr;
  self->tray_channel = nullptr;
  self->sni_tray = nullptr;
  self->tray_icon = nullptr;
  self->close_to_tray = TRUE;
  self->force_quit = FALSE;
}

MyApplication* my_application_new() {
  // Set the program name to the application ID, which helps various systems
  // like GTK and desktop environments map this running application to its
  // corresponding .desktop file. This ensures better integration by allowing
  // the application to be recognized beyond its binary name.
  g_set_prgname(APPLICATION_ID);

#if GLIB_CHECK_VERSION(2, 74, 0)
  const GApplicationFlags flags = G_APPLICATION_DEFAULT_FLAGS;
#else
  const GApplicationFlags flags = G_APPLICATION_FLAGS_NONE;
#endif

  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", APPLICATION_ID, "flags",
                                     flags, nullptr));
}
