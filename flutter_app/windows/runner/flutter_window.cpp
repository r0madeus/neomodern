#include "flutter_window.h"

#include <optional>

#include "flutter/generated_plugin_registrant.h"
#include "resource.h"

namespace {
constexpr UINT kTrayCallbackMsg = WM_APP + 1;
constexpr UINT kTrayIconId = 1;
constexpr UINT kMenuShow = 1001;
constexpr UINT kMenuPlayPause = 1002;
constexpr UINT kMenuNext = 1003;
constexpr UINT kMenuQuit = 1004;
}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());
  SetupTrayChannel();
  ShowTrayIcon();

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::SetupTrayChannel() {
  tray_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(),
          "io.github.r0madeus.neomodern/desktop_tray",
          &flutter::StandardMethodCodec::GetInstance());

  tray_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        if (call.method_name() == "setCloseToTray") {
          if (const auto* args =
                  std::get_if<flutter::EncodableMap>(call.arguments())) {
            auto it = args->find(flutter::EncodableValue("enabled"));
            if (it != args->end()) {
              if (const auto* val = std::get_if<bool>(&it->second)) {
                close_to_tray_ = *val;
                if (close_to_tray_) {
                  ShowTrayIcon();
                } else {
                  RemoveTrayIcon();
                }
              }
            }
          }
          result->Success();
          return;
        }
        if (call.method_name() == "quit") {
          force_quit_ = true;
          RemoveTrayIcon();
          if (HWND hwnd = GetHandle()) {
            PostMessage(hwnd, WM_CLOSE, 0, 0);
          }
          result->Success();
          return;
        }
        result->NotImplemented();
      });
}

void FlutterWindow::ShowTrayIcon() {
  if (tray_icon_added_) return;
  HWND hwnd = GetHandle();
  if (!hwnd) return;
  ZeroMemory(&tray_icon_, sizeof(tray_icon_));
  tray_icon_.cbSize = sizeof(NOTIFYICONDATAW);
  tray_icon_.hWnd = hwnd;
  tray_icon_.uID = kTrayIconId;
  tray_icon_.uFlags = NIF_ICON | NIF_MESSAGE | NIF_TIP;
  tray_icon_.uCallbackMessage = kTrayCallbackMsg;
  tray_icon_.hIcon = LoadIcon(GetModuleHandle(nullptr),
                              MAKEINTRESOURCE(IDI_APP_ICON));
  wcscpy_s(tray_icon_.szTip, L"NeoModern");
  if (Shell_NotifyIconW(NIM_ADD, &tray_icon_)) {
    tray_icon_added_ = true;
  }
}

void FlutterWindow::RemoveTrayIcon() {
  if (!tray_icon_added_) return;
  Shell_NotifyIconW(NIM_DELETE, &tray_icon_);
  tray_icon_added_ = false;
}

void FlutterWindow::NotifyWindowVisibility(bool visible) {
  if (window_visible_ == visible) return;
  window_visible_ = visible;
  if (tray_channel_) {
    tray_channel_->InvokeMethod(
        "onWindowVisibilityChanged",
        std::make_unique<flutter::EncodableValue>(visible));
  }
}

void FlutterWindow::RestoreWindow(HWND hwnd) {
  ShowWindow(hwnd, SW_SHOW);
  ShowWindow(hwnd, SW_RESTORE);
  SetForegroundWindow(hwnd);
  NotifyWindowVisibility(true);
  if (flutter_controller_) {
    flutter_controller_->ForceRedraw();
  }
}

void FlutterWindow::ShowTrayMenu(HWND hwnd) {
  HMENU menu = CreatePopupMenu();
  if (!menu) return;
  AppendMenuW(menu, MF_STRING, kMenuShow, L"Show NeoModern");
  AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  AppendMenuW(menu, MF_STRING, kMenuPlayPause, L"Play / Pause");
  AppendMenuW(menu, MF_STRING, kMenuNext, L"Next Track");
  AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  AppendMenuW(menu, MF_STRING, kMenuQuit, L"Quit");

  POINT pt;
  GetCursorPos(&pt);
  SetForegroundWindow(hwnd);
  UINT cmd = TrackPopupMenu(menu, TPM_RETURNCMD | TPM_NONOTIFY | TPM_RIGHTBUTTON,
                            pt.x, pt.y, 0, hwnd, nullptr);
  DestroyMenu(menu);

  switch (cmd) {
    case kMenuShow:
      RestoreWindow(hwnd);
      break;
    case kMenuPlayPause:
      if (tray_channel_) {
        tray_channel_->InvokeMethod(
            "onTrayAction",
            std::make_unique<flutter::EncodableValue>("playPause"));
      }
      break;
    case kMenuNext:
      if (tray_channel_) {
        tray_channel_->InvokeMethod(
            "onTrayAction",
            std::make_unique<flutter::EncodableValue>("next"));
      }
      break;
    case kMenuQuit:
      force_quit_ = true;
      RemoveTrayIcon();
      PostMessage(hwnd, WM_CLOSE, 0, 0);
      break;
    default:
      break;
  }
}

void FlutterWindow::OnDestroy() {
  RemoveTrayIcon();
  tray_channel_.reset();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_CLOSE:
      if (close_to_tray_ && !force_quit_) {
        ShowTrayIcon();
        NotifyWindowVisibility(false);
        ShowWindow(hwnd, SW_HIDE);
        SetProcessWorkingSetSizeEx(GetCurrentProcess(),
                                   static_cast<SIZE_T>(-1),
                                   static_cast<SIZE_T>(-1), 0);
        return 0;
      }
      RemoveTrayIcon();
      break;
    case WM_SIZE:
      if (wparam == SIZE_MINIMIZED) {
        NotifyWindowVisibility(false);
      } else if ((wparam == SIZE_RESTORED || wparam == SIZE_MAXIMIZED) &&
                 IsWindowVisible(hwnd)) {
        NotifyWindowVisibility(true);
      }
      break;
    case kTrayCallbackMsg:
      if (lparam == WM_LBUTTONUP || lparam == WM_LBUTTONDBLCLK) {
        RestoreWindow(hwnd);
        return 0;
      }
      if (lparam == WM_RBUTTONUP || lparam == WM_CONTEXTMENU) {
        ShowTrayMenu(hwnd);
        return 0;
      }
      break;
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
