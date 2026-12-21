#ifndef RUNNER_DESKTOP_LYRICS_WINDOW_H_
#define RUNNER_DESKTOP_LYRICS_WINDOW_H_

#include <windows.h>

#include <functional>
#include <string>
#include <vector>

class DesktopLyricsWindow {
 public:
  using ActionCallback =
      std::function<void(const std::string& action, double x, double y,
                         bool locked)>;

  DesktopLyricsWindow();
  ~DesktopLyricsWindow();

  DesktopLyricsWindow(const DesktopLyricsWindow&) = delete;
  DesktopLyricsWindow& operator=(const DesktopLyricsWindow&) = delete;

  void SetActionCallback(ActionCallback callback) {
    action_callback_ = std::move(callback);
  }

  void Show(bool has_pos, int x, int y, double font_size, bool locked,
            bool two_lines);
  void Hide();
  void Destroy();
  void SetLocked(bool locked);
  void SetFontSize(double font_size);
  void UpdateLyric(const std::wstring& primary, const std::wstring& secondary,
                   bool is_playing, bool two_lines);

  bool IsVisible() const { return hwnd_ != nullptr && visible_; }

 private:
  struct ToolbarButton {
    std::string action;
    std::wstring label;
    RECT rect;
  };

  bool EnsureCreated();
  void ApplyWindowStyles();
  void ClampToVirtualScreen(int& x, int& y);
  void UpdateLayoutAndRender();
  void RenderLayered();
  void UpdateToolbarButtons();
  int HitTestButton(int x, int y) const;

  static LRESULT CALLBACK WndProc(HWND hwnd, UINT message, WPARAM wparam,
                                  LPARAM lparam);
  LRESULT HandleMessage(UINT message, WPARAM wparam, LPARAM lparam);

  HWND hwnd_ = nullptr;
  ULONG_PTR gdiplus_token_ = 0;
  bool gdiplus_started_ = false;
  bool visible_ = false;
  bool locked_ = false;
  bool hovered_ = false;
  bool tracking_mouse_ = false;
  bool is_playing_ = false;
  bool two_lines_ = true;
  bool has_custom_pos_ = false;
  int hovered_button_ = -1;
  double font_size_ = 28.0;
  int width_ = 780;
  int height_ = 136;

  std::wstring primary_text_ = L"PrismAura 桌面歌词";
  std::wstring secondary_text_;
  std::vector<ToolbarButton> buttons_;
  ActionCallback action_callback_;
};

#endif  // RUNNER_DESKTOP_LYRICS_WINDOW_H_
