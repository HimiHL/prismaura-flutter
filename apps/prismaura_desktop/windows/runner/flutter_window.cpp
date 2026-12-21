#include "flutter_window.h"

#include <optional>
#include <string>

#include "flutter/generated_plugin_registrant.h"

namespace {

std::wstring Utf8ToWide(const std::string& utf8) {
  if (utf8.empty()) return L"";
  const int needed = MultiByteToWideChar(
      CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()), nullptr, 0);
  if (needed <= 0) return L"";
  std::wstring out(static_cast<size_t>(needed), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()),
                      out.data(), needed);
  return out;
}

const flutter::EncodableValue* MapLookup(const flutter::EncodableMap& map,
                                         const char* key) {
  auto it = map.find(flutter::EncodableValue(std::string(key)));
  return it == map.end() ? nullptr : &it->second;
}

std::string MapString(const flutter::EncodableMap& map, const char* key) {
  const auto* v = MapLookup(map, key);
  if (v == nullptr) return "";
  if (const auto* s = std::get_if<std::string>(v)) return *s;
  return "";
}

bool MapBool(const flutter::EncodableMap& map, const char* key, bool fallback) {
  const auto* v = MapLookup(map, key);
  if (v == nullptr) return fallback;
  if (const auto* b = std::get_if<bool>(v)) return *b;
  return fallback;
}

std::optional<double> MapDouble(const flutter::EncodableMap& map,
                                const char* key) {
  const auto* v = MapLookup(map, key);
  if (v == nullptr) return std::nullopt;
  if (const auto* d = std::get_if<double>(v)) return *d;
  if (const auto* i = std::get_if<int32_t>(v)) return static_cast<double>(*i);
  if (const auto* i64 = std::get_if<int64_t>(v)) {
    return static_cast<double>(*i64);
  }
  return std::nullopt;
}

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

  desktop_lyrics_window_ = std::make_unique<DesktopLyricsWindow>();
  desktop_lyrics_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(),
          "prismaura/desktop_lyrics",
          &flutter::StandardMethodCodec::GetInstance());
  desktop_lyrics_window_->SetActionCallback(
      [this](const std::string& action, double x, double y, bool locked) {
        if (!desktop_lyrics_channel_) return;
        flutter::EncodableMap payload;
        payload[flutter::EncodableValue("action")] =
            flutter::EncodableValue(action);
        if (action == "position") {
          payload[flutter::EncodableValue("x")] = flutter::EncodableValue(x);
          payload[flutter::EncodableValue("y")] = flutter::EncodableValue(y);
        } else if (action == "lock") {
          payload[flutter::EncodableValue("locked")] =
              flutter::EncodableValue(locked);
        }
        desktop_lyrics_channel_->InvokeMethod(
            "onAction",
            std::make_unique<flutter::EncodableValue>(std::move(payload)));
      });
  desktop_lyrics_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        if (!desktop_lyrics_window_) {
          result->Success(flutter::EncodableValue(false));
          return;
        }
        const auto* args_map =
            call.arguments()
                ? std::get_if<flutter::EncodableMap>(call.arguments())
                : nullptr;
        const flutter::EncodableMap empty;
        const auto& args = args_map != nullptr ? *args_map : empty;
        const std::string& method = call.method_name();
        if (method == "show") {
          const auto x = MapDouble(args, "x");
          const auto y = MapDouble(args, "y");
          const double font_size = MapDouble(args, "fontSize").value_or(28.0);
          const bool locked = MapBool(args, "locked", false);
          const bool two_lines = MapBool(args, "twoLines", true);
          desktop_lyrics_window_->Show(
              x.has_value() && y.has_value(),
              static_cast<int>(x.value_or(0)), static_cast<int>(y.value_or(0)),
              font_size, locked, two_lines);
          result->Success(flutter::EncodableValue(true));
        } else if (method == "hide") {
          desktop_lyrics_window_->Hide();
          result->Success(flutter::EncodableValue(true));
        } else if (method == "setLocked") {
          desktop_lyrics_window_->SetLocked(MapBool(args, "locked", false));
          result->Success(flutter::EncodableValue(true));
        } else if (method == "setFontSize") {
          desktop_lyrics_window_->SetFontSize(
              MapDouble(args, "fontSize").value_or(28.0));
          result->Success(flutter::EncodableValue(true));
        } else if (method == "updateLyric") {
          desktop_lyrics_window_->UpdateLyric(
              Utf8ToWide(MapString(args, "primary")),
              Utf8ToWide(MapString(args, "secondary")),
              MapBool(args, "isPlaying", false),
              MapBool(args, "twoLines", true));
          result->Success(flutter::EncodableValue(true));
        } else {
          result->NotImplemented();
        }
      });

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
  if (desktop_lyrics_window_) {
    desktop_lyrics_window_->Destroy();
    desktop_lyrics_window_.reset();
  }
  desktop_lyrics_channel_.reset();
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
