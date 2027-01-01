#ifndef NEOMODERN_STATUS_NOTIFIER_ITEM_H_
#define NEOMODERN_STATUS_NOTIFIER_ITEM_H_

#include <gio/gio.h>

#include <functional>
#include <string>

// StatusNotifierItem tray icon with a com.canonical.dbusmenu context menu.
//
// Works on Wayland and X11 with any StatusNotifier host (KDE Plasma, GNOME
// AppIndicator extension, XFCE, etc.) and inside the Flatpak sandbox. When no
// host/watcher is available Register() fails and the caller can fall back to
// the legacy XEmbed GtkStatusIcon on X11.
class SniTray {
 public:
  struct Callbacks {
    std::function<void()> on_activate;
    std::function<void()> on_play_pause;
    std::function<void()> on_next;
    std::function<void()> on_quit;
  };

  SniTray(std::string app_id, std::string title, std::string icon_name,
          Callbacks callbacks);
  ~SniTray();

  SniTray(const SniTray&) = delete;
  SniTray& operator=(const SniTray&) = delete;

  // Connects to the session bus, exports the item and registers it with
  // org.kde.StatusNotifierWatcher. Returns false if no host is available.
  bool Register();

  // Removes the icon from the host and releases the bus name/objects.
  void Unregister();

  bool registered() const { return registered_; }

 private:
  static void OnSniMethodCall(GDBusConnection* connection,
                              const gchar* sender,
                              const gchar* object_path,
                              const gchar* interface_name,
                              const gchar* method_name, GVariant* parameters,
                              GDBusMethodInvocation* invocation,
                              gpointer user_data);
  static GVariant* OnSniGetProperty(GDBusConnection* connection,
                                    const gchar* sender,
                                    const gchar* object_path,
                                    const gchar* interface_name,
                                    const gchar* property_name, GError** error,
                                    gpointer user_data);
  static void OnMenuMethodCall(GDBusConnection* connection,
                               const gchar* sender,
                               const gchar* object_path,
                               const gchar* interface_name,
                               const gchar* method_name,
                               GVariant* parameters,
                               GDBusMethodInvocation* invocation,
                               gpointer user_data);
  static GVariant* OnMenuGetProperty(GDBusConnection* connection,
                                     const gchar* sender,
                                     const gchar* object_path,
                                     const gchar* interface_name,
                                     const gchar* property_name, GError** error,
                                     gpointer user_data);

  void DispatchMenuEvent(gint32 id);
  GVariant* BuildMenuLayout(gint32 id, gboolean include_children) const;
  GVariant* MenuItemProperties(gint32 id) const;
  void ReleaseRegistration();

  std::string app_id_;
  std::string title_;
  std::string icon_name_;
  std::string service_name_;
  Callbacks callbacks_;

  GDBusConnection* connection_ = nullptr;
  GDBusNodeInfo* sni_info_ = nullptr;
  GDBusNodeInfo* menu_info_ = nullptr;
  guint sni_registration_ = 0;
  guint menu_registration_ = 0;
  bool owns_name_ = false;
  bool registered_ = false;
};

#endif  // NEOMODERN_STATUS_NOTIFIER_ITEM_H_
