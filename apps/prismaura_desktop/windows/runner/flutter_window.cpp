#include "flutter_window.h"

#include <optional>

#include "flutter/generated_plugin_registrant.h"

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

  // Native Win32 global hardware media keys (Play/Pause, Next, Prev, Stop)
  // that work even when PrismAura is minimized to tray or unfocused.
  media_key_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(),
          "prismaura/media_keys",
          &flutter::StandardMethodCodec::GetInstance());
  HWND hwnd = GetHandle();
  if (hwnd != nullptr) {
    RegisterHotKey(hwnd, 9001, MOD_NOREPEAT, VK_MEDIA_PLAY_PAUSE);
    RegisterHotKey(hwnd, 9002, MOD_NOREPEAT, VK_MEDIA_NEXT_TRACK);
    RegisterHotKey(hwnd, 9003, MOD_NOREPEAT, VK_MEDIA_PREV_TRACK);
    RegisterHotKey(hwnd, 9004, MOD_NOREPEAT, VK_MEDIA_STOP);
  }

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  HWND hwnd = GetHandle();
  if (hwnd != nullptr) {
    UnregisterHotKey(hwnd, 9001);
    UnregisterHotKey(hwnd, 9002);
    UnregisterHotKey(hwnd, 9003);
    UnregisterHotKey(hwnd, 9004);
  }
  media_key_channel_.reset();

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
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
    case WM_HOTKEY: {
      if (media_key_channel_) {
        const char* action = nullptr;
        switch (wparam) {
          case 9001:
            action = "play_pause";
            break;
          case 9002:
            action = "next";
            break;
          case 9003:
            action = "previous";
            break;
          case 9004:
            action = "stop";
            break;
        }
        if (action != nullptr) {
          media_key_channel_->InvokeMethod(
              "onMediaKey",
              std::make_unique<flutter::EncodableValue>(std::string(action)));
          return 0;
        }
      }
      break;
    }
    case WM_APPCOMMAND: {
      if (media_key_channel_) {
        const auto cmd = GET_APPCOMMAND_LPARAM(lparam);
        const char* action = nullptr;
        switch (cmd) {
          case APPCOMMAND_MEDIA_PLAY_PAUSE:
            action = "play_pause";
            break;
          case APPCOMMAND_MEDIA_PLAY:
            action = "play";
            break;
          case APPCOMMAND_MEDIA_PAUSE:
            action = "pause";
            break;
          case APPCOMMAND_MEDIA_STOP:
            action = "stop";
            break;
          case APPCOMMAND_MEDIA_NEXTTRACK:
            action = "next";
            break;
          case APPCOMMAND_MEDIA_PREVIOUSTRACK:
            action = "previous";
            break;
        }
        if (action != nullptr) {
          media_key_channel_->InvokeMethod(
              "onMediaKey",
              std::make_unique<flutter::EncodableValue>(std::string(action)));
          return TRUE;
        }
      }
      break;
    }
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
