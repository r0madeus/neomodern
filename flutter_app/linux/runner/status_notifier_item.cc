#include "status_notifier_item.h"

#include <unistd.h>

#include <cstring>
#include <utility>

namespace {

constexpr gint32 kMenuRoot = 0;
constexpr gint32 kMenuShow = 1;
constexpr gint32 kMenuSeparator1 = 2;
constexpr gint32 kMenuPlayPause = 3;
constexpr gint32 kMenuNext = 4;
constexpr gint32 kMenuSeparator2 = 5;
constexpr gint32 kMenuQuit = 6;
constexpr guint32 kMenuRevision = 1;

constexpr gchar kSniObjectPath[] = "/StatusNotifierItem";
constexpr gchar kMenuObjectPath[] = "/MenuBar";
constexpr gchar kWatcherName[] = "org.kde.StatusNotifierWatcher";
constexpr gchar kWatcherPath[] = "/StatusNotifierWatcher";

constexpr gchar kSniXml[] = R"XML(
<node>
  <interface name="org.kde.StatusNotifierItem">
    <property name="Category" type="s" access="read"/>
    <property name="Id" type="s" access="read"/>
    <property name="Title" type="s" access="read"/>
    <property name="Status" type="s" access="read"/>
    <property name="WindowId" type="i" access="read"/>
    <property name="IconThemePath" type="s" access="read"/>
    <property name="Menu" type="o" access="read"/>
    <property name="ItemIsMenu" type="b" access="read"/>
    <property name="IconName" type="s" access="read"/>
    <property name="IconPixmap" type="a(iiay)" access="read"/>
    <property name="OverlayIconName" type="s" access="read"/>
    <property name="OverlayIconPixmap" type="a(iiay)" access="read"/>
    <property name="AttentionIconName" type="s" access="read"/>
    <property name="AttentionIconPixmap" type="a(iiay)" access="read"/>
    <property name="AttentionMovieName" type="s" access="read"/>
    <property name="ToolTip" type="(sa(iiay)ss)" access="read"/>
    <method name="ContextMenu">
      <arg name="x" type="i" direction="in"/>
      <arg name="y" type="i" direction="in"/>
    </method>
    <method name="Activate">
      <arg name="x" type="i" direction="in"/>
      <arg name="y" type="i" direction="in"/>
    </method>
    <method name="SecondaryActivate">
      <arg name="x" type="i" direction="in"/>
      <arg name="y" type="i" direction="in"/>
    </method>
    <method name="Scroll">
      <arg name="delta" type="i" direction="in"/>
      <arg name="orientation" type="s" direction="in"/>
    </method>
    <method name="ProvideXdgActivationToken">
      <arg name="token" type="s" direction="in"/>
    </method>
    <signal name="NewTitle"/>
    <signal name="NewIcon"/>
    <signal name="NewAttentionIcon"/>
    <signal name="NewOverlayIcon"/>
    <signal name="NewMenu"/>
    <signal name="NewToolTip"/>
    <signal name="NewStatus">
      <arg name="status" type="s"/>
    </signal>
  </interface>
</node>
)XML";

constexpr gchar kMenuXml[] = R"XML(
<node>
  <interface name="com.canonical.dbusmenu">
    <property name="Version" type="u" access="read"/>
    <property name="TextDirection" type="s" access="read"/>
    <property name="Status" type="s" access="read"/>
    <property name="IconThemePath" type="as" access="read"/>
    <method name="GetLayout">
      <arg name="parentId" type="i" direction="in"/>
      <arg name="recursionDepth" type="i" direction="in"/>
      <arg name="propertyNames" type="as" direction="in"/>
      <arg name="revision" type="u" direction="out"/>
      <arg name="layout" type="(ia{sv}av)" direction="out"/>
    </method>
    <method name="GetGroupProperties">
      <arg name="ids" type="ai" direction="in"/>
      <arg name="propertyNames" type="as" direction="in"/>
      <arg name="properties" type="a(ia{sv})" direction="out"/>
    </method>
    <method name="GetProperty">
      <arg name="id" type="i" direction="in"/>
      <arg name="name" type="s" direction="in"/>
      <arg name="value" type="v" direction="out"/>
    </method>
    <method name="Event">
      <arg name="id" type="i" direction="in"/>
      <arg name="eventId" type="s" direction="in"/>
      <arg name="data" type="v" direction="in"/>
      <arg name="timestamp" type="u" direction="in"/>
    </method>
    <method name="EventGroup">
      <arg name="events" type="a(isvu)" direction="in"/>
      <arg name="idErrors" type="ai" direction="out"/>
    </method>
    <method name="AboutToShow">
      <arg name="id" type="i" direction="in"/>
      <arg name="needUpdate" type="b" direction="out"/>
    </method>
    <method name="AboutToShowGroup">
      <arg name="ids" type="ai" direction="in"/>
      <arg name="updatesNeeded" type="ai" direction="out"/>
      <arg name="idErrors" type="ai" direction="out"/>
    </method>
    <signal name="ItemsPropertiesUpdated">
      <arg name="updatedProps" type="a(ia{sv})"/>
      <arg name="removedProps" type="a(ias)"/>
    </signal>
    <signal name="LayoutUpdated">
      <arg name="revision" type="u"/>
      <arg name="parent" type="i"/>
    </signal>
  </interface>
</node>
)XML";

GVariant* EmptyPixmaps() {
  return g_variant_new_array(G_VARIANT_TYPE("(iiay)"), nullptr, 0);
}

GVariant* EmptyStringArray() {
  return g_variant_new_array(G_VARIANT_TYPE("s"), nullptr, 0);
}

void ReturnError(GDBusMethodInvocation* invocation, const gchar* message) {
  g_dbus_method_invocation_return_error(invocation, G_IO_ERROR,
                                        G_IO_ERROR_NOT_SUPPORTED, "%s", message);
}

bool IsKnownMenuId(gint32 id) {
  return id >= kMenuRoot && id <= kMenuQuit;
}

void AppendMenuItemProperties(GVariantBuilder* props, gint32 id) {
  switch (id) {
    case kMenuRoot:
      g_variant_builder_add(props, "{sv}", "children-display",
                            g_variant_new_string("submenu"));
      break;
    case kMenuShow:
      g_variant_builder_add(props, "{sv}", "label",
                            g_variant_new_string("Show NeoModern"));
      g_variant_builder_add(props, "{sv}", "enabled",
                            g_variant_new_boolean(TRUE));
      break;
    case kMenuPlayPause:
      g_variant_builder_add(props, "{sv}", "label",
                            g_variant_new_string("Play / Pause"));
      g_variant_builder_add(props, "{sv}", "enabled",
                            g_variant_new_boolean(TRUE));
      break;
    case kMenuNext:
      g_variant_builder_add(props, "{sv}", "label",
                            g_variant_new_string("Next Track"));
      g_variant_builder_add(props, "{sv}", "enabled",
                            g_variant_new_boolean(TRUE));
      break;
    case kMenuQuit:
      g_variant_builder_add(props, "{sv}", "label",
                            g_variant_new_string("Quit"));
      g_variant_builder_add(props, "{sv}", "enabled",
                            g_variant_new_boolean(TRUE));
      break;
    case kMenuSeparator1:
    case kMenuSeparator2:
      g_variant_builder_add(props, "{sv}", "type",
                            g_variant_new_string("separator"));
      break;
    default:
      break;
  }
}

}  // namespace

SniTray::SniTray(std::string app_id, std::string title,
                 std::string icon_name, Callbacks callbacks)
    : app_id_(std::move(app_id)),
      title_(std::move(title)),
      icon_name_(std::move(icon_name)),
      callbacks_(std::move(callbacks)) {}

SniTray::~SniTray() { Unregister(); }

bool SniTray::Register() {
  if (registered_) return true;

  if (connection_ == nullptr) {
    GError* error = nullptr;
    connection_ = g_bus_get_sync(G_BUS_TYPE_SESSION, nullptr, &error);
    if (connection_ == nullptr) {
      g_warning("StatusNotifierItem: session bus unavailable: %s",
                error != nullptr ? error->message : "unknown error");
      g_clear_error(&error);
      return false;
    }
  }

  if (sni_info_ == nullptr) {
    GError* error = nullptr;
    sni_info_ = g_dbus_node_info_new_for_xml(kSniXml, &error);
    if (sni_info_ == nullptr) {
      g_warning("StatusNotifierItem: invalid SNI XML: %s",
                error != nullptr ? error->message : "unknown error");
      g_clear_error(&error);
      return false;
    }
    menu_info_ = g_dbus_node_info_new_for_xml(kMenuXml, &error);
    if (menu_info_ == nullptr) {
      g_warning("StatusNotifierItem: invalid menu XML: %s",
                error != nullptr ? error->message : "unknown error");
      g_clear_error(&error);
      g_clear_pointer(&sni_info_, g_dbus_node_info_unref);
      return false;
    }
  }

  static const GDBusInterfaceVTable sni_vtable = {
      SniTray::OnSniMethodCall, SniTray::OnSniGetProperty, nullptr};
  static const GDBusInterfaceVTable menu_vtable = {
      SniTray::OnMenuMethodCall, SniTray::OnMenuGetProperty, nullptr};

  GError* error = nullptr;
  sni_registration_ = g_dbus_connection_register_object(
      connection_, kSniObjectPath, sni_info_->interfaces[0], &sni_vtable, this,
      nullptr, &error);
  if (sni_registration_ == 0) {
    g_warning("StatusNotifierItem: failed to export item: %s",
              error != nullptr ? error->message : "unknown error");
    g_clear_error(&error);
    ReleaseRegistration();
    return false;
  }
  menu_registration_ = g_dbus_connection_register_object(
      connection_, kMenuObjectPath, menu_info_->interfaces[0], &menu_vtable,
      this, nullptr, &error);
  if (menu_registration_ == 0) {
    g_warning("StatusNotifierItem: failed to export menu: %s",
              error != nullptr ? error->message : "unknown error");
    g_clear_error(&error);
    ReleaseRegistration();
    return false;
  }

  service_name_ =
      "org.kde.StatusNotifierItem-" + std::to_string(static_cast<long>(getpid())) +
      "-1";

  GVariant* reply = g_dbus_connection_call_sync(
      connection_, "org.freedesktop.DBus", "/org/freedesktop/DBus",
      "org.freedesktop.DBus", "RequestName",
      g_variant_new("(su)", service_name_.c_str(), 0u), G_VARIANT_TYPE("(u)"),
      G_DBUS_CALL_FLAGS_NONE, 1000, nullptr, &error);
  if (reply == nullptr) {
    g_warning("StatusNotifierItem: failed to own %s: %s",
              service_name_.c_str(),
              error != nullptr ? error->message : "unknown error");
    g_clear_error(&error);
    ReleaseRegistration();
    return false;
  }
  guint32 request_result = 0;
  g_variant_get(reply, "(u)", &request_result);
  g_variant_unref(reply);
  if (request_result != 1 && request_result != 4) {
    g_warning("StatusNotifierItem: bus name %s rejected (%u)",
              service_name_.c_str(), request_result);
    ReleaseRegistration();
    return false;
  }
  owns_name_ = true;

  reply = g_dbus_connection_call_sync(
      connection_, kWatcherName, kWatcherPath, kWatcherName,
      "RegisterStatusNotifierItem", g_variant_new("(s)", service_name_.c_str()),
      nullptr, G_DBUS_CALL_FLAGS_NONE, 2000, nullptr, &error);
  if (reply == nullptr) {
    g_debug("StatusNotifierItem: no watcher registered: %s",
            error != nullptr ? error->message : "unknown error");
    g_clear_error(&error);
    ReleaseRegistration();
    return false;
  }
  g_variant_unref(reply);
  registered_ = true;
  return true;
}

void SniTray::Unregister() {
  if (registered_) registered_ = false;
  ReleaseRegistration();
  if (connection_ != nullptr) {
    g_clear_object(&connection_);
  }
}

void SniTray::ReleaseRegistration() {
  if (connection_ != nullptr) {
    if (sni_registration_ != 0) {
      g_dbus_connection_unregister_object(connection_, sni_registration_);
      sni_registration_ = 0;
    }
    if (menu_registration_ != 0) {
      g_dbus_connection_unregister_object(connection_, menu_registration_);
      menu_registration_ = 0;
    }
    if (owns_name_ && !service_name_.empty()) {
      GError* error = nullptr;
      GVariant* reply = g_dbus_connection_call_sync(
          connection_, "org.freedesktop.DBus", "/org/freedesktop/DBus",
          "org.freedesktop.DBus", "ReleaseName",
          g_variant_new("(s)", service_name_.c_str()), G_VARIANT_TYPE("(u)"),
          G_DBUS_CALL_FLAGS_NONE, 1000, nullptr, &error);
      if (reply != nullptr) {
        g_variant_unref(reply);
      } else {
        g_clear_error(&error);
      }
      owns_name_ = false;
    }
  }
  g_clear_pointer(&sni_info_, g_dbus_node_info_unref);
  g_clear_pointer(&menu_info_, g_dbus_node_info_unref);
}

void SniTray::OnSniMethodCall(GDBusConnection* connection,
                              const gchar* sender, const gchar* object_path,
                              const gchar* interface_name,
                              const gchar* method_name, GVariant* parameters,
                              GDBusMethodInvocation* invocation,
                              gpointer user_data) {
  (void)connection;
  (void)sender;
  (void)object_path;
  (void)interface_name;
  SniTray* self = static_cast<SniTray*>(user_data);

  if (strcmp(method_name, "Activate") == 0) {
    if (self->callbacks_.on_activate) self->callbacks_.on_activate();
  } else if (strcmp(method_name, "SecondaryActivate") == 0) {
    if (self->callbacks_.on_play_pause) self->callbacks_.on_play_pause();
  } else if (strcmp(method_name, "ContextMenu") == 0 ||
             strcmp(method_name, "Scroll") == 0 ||
             strcmp(method_name, "ProvideXdgActivationToken") == 0) {
    // No-op: the host renders the context menu from the exported dbusmenu.
  } else {
    (void)parameters;
    ReturnError(invocation, "unsupported StatusNotifierItem method");
    return;
  }
  g_dbus_method_invocation_return_value(invocation, nullptr);
}

GVariant* SniTray::OnSniGetProperty(GDBusConnection* connection,
                                    const gchar* sender,
                                    const gchar* object_path,
                                    const gchar* interface_name,
                                    const gchar* property_name, GError** error,
                                    gpointer user_data) {
  (void)connection;
  (void)sender;
  (void)object_path;
  (void)interface_name;
  SniTray* self = static_cast<SniTray*>(user_data);

  if (strcmp(property_name, "Category") == 0) {
    return g_variant_new_string("ApplicationStatus");
  }
  if (strcmp(property_name, "Id") == 0) {
    return g_variant_new_string(self->app_id_.c_str());
  }
  if (strcmp(property_name, "Title") == 0) {
    return g_variant_new_string(self->title_.c_str());
  }
  if (strcmp(property_name, "Status") == 0) {
    return g_variant_new_string("Active");
  }
  if (strcmp(property_name, "WindowId") == 0) {
    return g_variant_new_int32(0);
  }
  if (strcmp(property_name, "IconThemePath") == 0) {
    return g_variant_new_string("");
  }
  if (strcmp(property_name, "Menu") == 0) {
    return g_variant_new_object_path(kMenuObjectPath);
  }
  if (strcmp(property_name, "ItemIsMenu") == 0) {
    return g_variant_new_boolean(FALSE);
  }
  if (strcmp(property_name, "IconName") == 0) {
    return g_variant_new_string(self->icon_name_.c_str());
  }
  if (strcmp(property_name, "OverlayIconName") == 0 ||
      strcmp(property_name, "AttentionIconName") == 0 ||
      strcmp(property_name, "AttentionMovieName") == 0) {
    return g_variant_new_string("");
  }
  if (strcmp(property_name, "IconPixmap") == 0 ||
      strcmp(property_name, "OverlayIconPixmap") == 0 ||
      strcmp(property_name, "AttentionIconPixmap") == 0) {
    return EmptyPixmaps();
  }
  if (strcmp(property_name, "ToolTip") == 0) {
    return g_variant_new("(s@a(iiay)ss)", self->icon_name_.c_str(),
                         EmptyPixmaps(), self->title_.c_str(),
                         "Local-first music player");
  }
  g_set_error(error, G_IO_ERROR, G_IO_ERROR_NOT_SUPPORTED,
              "unknown StatusNotifierItem property %s", property_name);
  return nullptr;
}

GVariant* SniTray::MenuItemProperties(gint32 id) const {
  GVariantBuilder props;
  g_variant_builder_init(&props, G_VARIANT_TYPE("a{sv}"));
  AppendMenuItemProperties(&props, id);
  return g_variant_builder_end(&props);
}

GVariant* SniTray::BuildMenuLayout(gint32 id,
                                   gboolean include_children) const {
  GVariantBuilder props;
  g_variant_builder_init(&props, G_VARIANT_TYPE("a{sv}"));
  GVariantBuilder children;
  g_variant_builder_init(&children, G_VARIANT_TYPE("av"));

  AppendMenuItemProperties(&props, id);
  if (id == kMenuRoot && include_children) {
    const gint32 ids[] = {kMenuShow, kMenuSeparator1, kMenuPlayPause,
                          kMenuNext, kMenuSeparator2, kMenuQuit};
    for (gint32 child : ids) {
      g_variant_builder_add(&children, "v", BuildMenuLayout(child, FALSE));
    }
  }

  return g_variant_new("(i@a{sv}@av)", id, g_variant_builder_end(&props),
                       g_variant_builder_end(&children));
}

void SniTray::DispatchMenuEvent(gint32 id) {
  if (id == kMenuShow) {
    if (callbacks_.on_activate) callbacks_.on_activate();
  } else if (id == kMenuPlayPause) {
    if (callbacks_.on_play_pause) callbacks_.on_play_pause();
  } else if (id == kMenuNext) {
    if (callbacks_.on_next) callbacks_.on_next();
  } else if (id == kMenuQuit) {
    if (callbacks_.on_quit) callbacks_.on_quit();
  }
}

void SniTray::OnMenuMethodCall(GDBusConnection* connection,
                               const gchar* sender, const gchar* object_path,
                               const gchar* interface_name,
                               const gchar* method_name, GVariant* parameters,
                               GDBusMethodInvocation* invocation,
                               gpointer user_data) {
  (void)connection;
  (void)sender;
  (void)object_path;
  (void)interface_name;
  SniTray* self = static_cast<SniTray*>(user_data);

  if (strcmp(method_name, "GetLayout") == 0) {
    gint32 parent_id = 0;
    gint32 recursion_depth = 0;
    GVariant* property_names = nullptr;
    g_variant_get(parameters, "(ii@as)", &parent_id, &recursion_depth,
                  &property_names);
    g_variant_unref(property_names);
    GVariant* layout = self->BuildMenuLayout(
        IsKnownMenuId(parent_id) ? parent_id : kMenuRoot,
        recursion_depth != 0);
    g_dbus_method_invocation_return_value(
        invocation, g_variant_new("(u@(ia{sv}av))", kMenuRevision, layout));
    return;
  }

  if (strcmp(method_name, "GetGroupProperties") == 0) {
    GVariantIter* ids = nullptr;
    GVariant* property_names = nullptr;
    g_variant_get(parameters, "(ai@as)", &ids, &property_names);
    g_variant_unref(property_names);
    GVariantBuilder result;
    g_variant_builder_init(&result, G_VARIANT_TYPE("a(ia{sv})"));
    gint32 id = 0;
    while (g_variant_iter_next(ids, "i", &id)) {
      g_variant_builder_add(&result, "(i@a{sv})", id,
                            self->MenuItemProperties(id));
    }
    g_variant_iter_free(ids);
    g_dbus_method_invocation_return_value(
        invocation,
        g_variant_new("(@a(ia{sv}))", g_variant_builder_end(&result)));
    return;
  }

  if (strcmp(method_name, "GetProperty") == 0) {
    gint32 id = 0;
    const gchar* name = nullptr;
    g_variant_get(parameters, "(i&s)", &id, &name);
    GVariant* props = self->MenuItemProperties(id);
    GVariantIter iter;
    g_variant_iter_init(&iter, props);
    const gchar* key = nullptr;
    GVariant* value = nullptr;
    GVariant* found = nullptr;
    while (g_variant_iter_loop(&iter, "{&sv}", &key, &value)) {
      if (strcmp(key, name) == 0) {
        found = g_variant_ref(value);
        g_variant_unref(value);
        break;
      }
    }
    g_variant_unref(props);
    if (found == nullptr) {
      ReturnError(invocation, "unknown dbusmenu property");
      return;
    }
    GVariant* reply = g_variant_new("(v)", found);
    g_variant_unref(found);
    g_dbus_method_invocation_return_value(invocation, reply);
    return;
  }

  if (strcmp(method_name, "Event") == 0) {
    gint32 id = 0;
    const gchar* event_id = nullptr;
    GVariant* data = nullptr;
    guint32 timestamp = 0;
    g_variant_get(parameters, "(i&s@vu)", &id, &event_id, &data, &timestamp);
    if (strcmp(event_id, "clicked") == 0) {
      self->DispatchMenuEvent(id);
    }
    g_variant_unref(data);
    g_dbus_method_invocation_return_value(invocation, nullptr);
    return;
  }

  if (strcmp(method_name, "EventGroup") == 0) {
    GVariantIter* events = nullptr;
    g_variant_get(parameters, "(a(isvu))", &events);
    GVariantIter* iter = events;
    while (iter != nullptr) {
      gint32 id = 0;
      const gchar* event_id = nullptr;
      GVariant* data = nullptr;
      guint32 timestamp = 0;
      if (!g_variant_iter_next(iter, "(i&s@vu)", &id, &event_id, &data,
                               &timestamp)) {
        break;
      }
      if (strcmp(event_id, "clicked") == 0) {
        self->DispatchMenuEvent(id);
        if (id == kMenuQuit) {
          g_variant_unref(data);
          break;
        }
      }
      g_variant_unref(data);
    }
    g_variant_iter_free(events);
    GVariantBuilder errors;
    g_variant_builder_init(&errors, G_VARIANT_TYPE("ai"));
    g_dbus_method_invocation_return_value(
        invocation, g_variant_new("(@ai)", g_variant_builder_end(&errors)));
    return;
  }

  if (strcmp(method_name, "AboutToShow") == 0) {
    g_dbus_method_invocation_return_value(invocation,
                                          g_variant_new("(b)", FALSE));
    return;
  }

  if (strcmp(method_name, "AboutToShowGroup") == 0) {
    GVariantBuilder updates;
    g_variant_builder_init(&updates, G_VARIANT_TYPE("ai"));
    GVariantBuilder errors;
    g_variant_builder_init(&errors, G_VARIANT_TYPE("ai"));
    g_dbus_method_invocation_return_value(
        invocation, g_variant_new("(@ai@ai)",
                                  g_variant_builder_end(&updates),
                                  g_variant_builder_end(&errors)));
    return;
  }

  ReturnError(invocation, "unsupported dbusmenu method");
}

GVariant* SniTray::OnMenuGetProperty(GDBusConnection* connection,
                                     const gchar* sender,
                                     const gchar* object_path,
                                     const gchar* interface_name,
                                     const gchar* property_name, GError** error,
                                     gpointer user_data) {
  (void)connection;
  (void)sender;
  (void)object_path;
  (void)interface_name;
  (void)user_data;
  if (strcmp(property_name, "Version") == 0) {
    return g_variant_new_uint32(3);
  }
  if (strcmp(property_name, "TextDirection") == 0) {
    return g_variant_new_string("ltr");
  }
  if (strcmp(property_name, "Status") == 0) {
    return g_variant_new_string("normal");
  }
  if (strcmp(property_name, "IconThemePath") == 0) {
    return EmptyStringArray();
  }
  g_set_error(error, G_IO_ERROR, G_IO_ERROR_NOT_SUPPORTED,
              "unknown dbusmenu property %s", property_name);
  return nullptr;
}
