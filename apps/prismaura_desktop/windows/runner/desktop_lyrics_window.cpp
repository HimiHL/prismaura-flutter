#include "desktop_lyrics_window.h"

#include <gdiplus.h>
#include <windowsx.h>

#include <algorithm>
#include <cmath>

namespace {

constexpr wchar_t kDesktopLyricsClassName[] = L"PRISMAURA_DESKTOP_LYRICS_WND";

void AddRoundedRectPath(Gdiplus::GraphicsPath& path, Gdiplus::RectF rect,
                        float radius) {
  const float d = radius * 2.0f;
  path.AddArc(rect.X, rect.Y, d, d, 180.0f, 90.0f);
  path.AddArc(rect.X + rect.Width - d, rect.Y, d, d, 270.0f, 90.0f);
  path.AddArc(rect.X + rect.Width - d, rect.Y + rect.Height - d, d, d, 0.0f,
              90.0f);
  path.AddArc(rect.X, rect.Y + rect.Height - d, d, d, 90.0f, 90.0f);
  path.CloseFigure();
}

void DrawOutlinedCenteredText(Gdiplus::Graphics& g, const std::wstring& text,
                              const Gdiplus::FontFamily& family, int style,
                              float em_size, const Gdiplus::RectF& layout_rect,
                              Gdiplus::Color top_color,
                              Gdiplus::Color bottom_color,
                              float outline_width) {
  if (text.empty()) return;

  Gdiplus::StringFormat fmt;
  fmt.SetAlignment(Gdiplus::StringAlignmentCenter);
  fmt.SetLineAlignment(Gdiplus::StringAlignmentCenter);
  fmt.SetTrimming(Gdiplus::StringTrimmingEllipsisCharacter);
  fmt.SetFormatFlags(Gdiplus::StringFormatFlagsNoWrap);

  // Soft drop shadow
  Gdiplus::GraphicsPath shadow_path;
  Gdiplus::RectF shadow_rect = layout_rect;
  shadow_rect.Y += 2.2f;
  shadow_path.AddString(text.c_str(), -1, &family, style, em_size, shadow_rect,
                        &fmt);
  Gdiplus::Pen shadow_pen(Gdiplus::Color(115, 0, 0, 0), outline_width + 2.4f);
  shadow_pen.SetLineJoin(Gdiplus::LineJoinRound);
  g.DrawPath(&shadow_pen, &shadow_path);

  // Crisp dark outline + gradient fill
  Gdiplus::GraphicsPath text_path;
  text_path.AddString(text.c_str(), -1, &family, style, em_size, layout_rect,
                      &fmt);
  Gdiplus::Pen outline_pen(Gdiplus::Color(220, 14, 14, 18), outline_width);
  outline_pen.SetLineJoin(Gdiplus::LineJoinRound);
  g.DrawPath(&outline_pen, &text_path);

  Gdiplus::LinearGradientBrush fill_brush(
      Gdiplus::PointF(layout_rect.X, layout_rect.Y),
      Gdiplus::PointF(layout_rect.X, layout_rect.Y + layout_rect.Height),
      top_color, bottom_color);
  g.FillPath(&fill_brush, &text_path);
}

}  // namespace

DesktopLyricsWindow::DesktopLyricsWindow() = default;

DesktopLyricsWindow::~DesktopLyricsWindow() {
  Destroy();
  if (gdiplus_started_) {
    Gdiplus::GdiplusShutdown(gdiplus_token_);
    gdiplus_started_ = false;
  }
}

bool DesktopLyricsWindow::EnsureCreated() {
  if (hwnd_ != nullptr) return true;
  if (!gdiplus_started_) {
    Gdiplus::GdiplusStartupInput input;
    if (Gdiplus::GdiplusStartup(&gdiplus_token_, &input, nullptr) ==
        Gdiplus::Ok) {
      gdiplus_started_ = true;
    } else {
      return false;
    }
  }

  HINSTANCE instance = GetModuleHandle(nullptr);
  WNDCLASSEXW wc = {};
  wc.cbSize = sizeof(WNDCLASSEXW);
  wc.style = CS_HREDRAW | CS_VREDRAW;
  wc.lpfnWndProc = &DesktopLyricsWindow::WndProc;
  wc.hInstance = instance;
  wc.hCursor = LoadCursor(nullptr, IDC_ARROW);
  wc.lpszClassName = kDesktopLyricsClassName;

  RegisterClassExW(&wc);

  const DWORD ex_style =
      WS_EX_LAYERED | WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE;
  hwnd_ = CreateWindowExW(ex_style, kDesktopLyricsClassName,
                          L"PrismAura Desktop Lyrics", WS_POPUP, 0, 0, width_,
                          height_, nullptr, nullptr, instance, this);
  return hwnd_ != nullptr;
}

void DesktopLyricsWindow::ClampToVirtualScreen(int& x, int& y) {
  const int vx = GetSystemMetrics(SM_XVIRTUALSCREEN);
  const int vy = GetSystemMetrics(SM_YVIRTUALSCREEN);
  const int vw = GetSystemMetrics(SM_CXVIRTUALSCREEN);
  const int vh = GetSystemMetrics(SM_CYVIRTUALSCREEN);
  const int min_x = vx - width_ + 80;
  const int max_x = vx + vw - 80;
  const int min_y = vy;
  const int max_y = vy + vh - 40;
  x = std::clamp(x, min_x, max_x);
  y = std::clamp(y, min_y, max_y);
}

void DesktopLyricsWindow::ApplyWindowStyles() {
  if (hwnd_ == nullptr) return;
  LONG_PTR ex_style = GetWindowLongPtrW(hwnd_, GWL_EXSTYLE);
  ex_style |=
      (WS_EX_LAYERED | WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE);
  if (locked_) {
    ex_style |= WS_EX_TRANSPARENT;
  } else {
    ex_style &= ~WS_EX_TRANSPARENT;
  }
  SetWindowLongPtrW(hwnd_, GWL_EXSTYLE, ex_style);
  SetWindowPos(hwnd_, HWND_TOPMOST, 0, 0, 0, 0,
               SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_FRAMECHANGED);
}

void DesktopLyricsWindow::Show(bool has_pos, int x, int y, double font_size,
                               bool locked, bool two_lines) {
  font_size_ = std::clamp(font_size, 18.0, 48.0);
  locked_ = locked;
  two_lines_ = two_lines;
  if (!EnsureCreated()) return;

  UpdateLayoutAndRender();

  if (has_pos) {
    has_custom_pos_ = true;
    ClampToVirtualScreen(x, y);
    SetWindowPos(hwnd_, HWND_TOPMOST, x, y, width_, height_,
                 SWP_NOACTIVATE | SWP_SHOWWINDOW);
  } else if (!has_custom_pos_) {
    RECT work = {};
    SystemParametersInfoW(SPI_GETWORKAREA, 0, &work, 0);
    const int cx = work.left + ((work.right - work.left) - width_) / 2;
    const int cy = work.bottom - height_ - 28;
    SetWindowPos(hwnd_, HWND_TOPMOST, cx, cy, width_, height_,
                 SWP_NOACTIVATE | SWP_SHOWWINDOW);
  } else {
    SetWindowPos(hwnd_, HWND_TOPMOST, 0, 0, width_, height_,
                 SWP_NOMOVE | SWP_NOACTIVATE | SWP_SHOWWINDOW);
  }

  visible_ = true;
  ApplyWindowStyles();
  ShowWindow(hwnd_, SW_SHOWNOACTIVATE);
  RenderLayered();
}

void DesktopLyricsWindow::Hide() {
  visible_ = false;
  hovered_ = false;
  hovered_button_ = -1;
  if (hwnd_ != nullptr) {
    ShowWindow(hwnd_, SW_HIDE);
  }
}

void DesktopLyricsWindow::Destroy() {
  visible_ = false;
  if (hwnd_ != nullptr) {
    DestroyWindow(hwnd_);
    hwnd_ = nullptr;
  }
}

void DesktopLyricsWindow::SetLocked(bool locked) {
  locked_ = locked;
  if (locked_) {
    hovered_ = false;
    hovered_button_ = -1;
  }
  ApplyWindowStyles();
  if (visible_) RenderLayered();
}

void DesktopLyricsWindow::SetFontSize(double font_size) {
  font_size_ = std::clamp(font_size, 18.0, 48.0);
  UpdateLayoutAndRender();
}

void DesktopLyricsWindow::UpdateLyric(const std::wstring& primary,
                                      const std::wstring& secondary,
                                      bool is_playing, bool two_lines) {
  primary_text_ = primary.empty() ? L"PrismAura" : primary;
  secondary_text_ = secondary;
  is_playing_ = is_playing;
  two_lines_ = two_lines;
  if (visible_) {
    UpdateLayoutAndRender();
  }
}

void DesktopLyricsWindow::UpdateToolbarButtons() {
  buttons_.clear();
  const int btn_w = 30;
  const int btn_h = 24;
  const int gap = 6;
  const int count = 7;
  const int total_w = count * btn_w + (count - 1) * gap;
  int start_x = (width_ - total_w) / 2;
  const int y = 8;

  const std::vector<std::pair<std::string, std::wstring>> specs = {
      {"prev", L"\u23EE"},
      {"toggle_play", is_playing_ ? L"\u23F8" : L"\u25B6"},
      {"next", L"\u23ED"},
      {"font_smaller", L"A-"},
      {"font_larger", L"A+"},
      {"lock", L"\u9501"},
      {"close", L"\u2715"},
  };

  for (const auto& spec : specs) {
    RECT r = {start_x, y, start_x + btn_w, y + btn_h};
    buttons_.push_back({spec.first, spec.second, r});
    start_x += btn_w + gap;
  }
}

int DesktopLyricsWindow::HitTestButton(int x, int y) const {
  if (locked_ || !hovered_) return -1;
  POINT pt = {x, y};
  for (size_t i = 0; i < buttons_.size(); ++i) {
    if (PtInRect(&buttons_[i].rect, pt)) {
      return static_cast<int>(i);
    }
  }
  return -1;
}

void DesktopLyricsWindow::UpdateLayoutAndRender() {
  const int desired_w = std::clamp(static_cast<int>(font_size_ * 27.0), 620, 1080);
  const int line1_h = static_cast<int>(font_size_ * 1.55);
  const int line2_h = two_lines_ ? static_cast<int>(font_size_ * 1.1) : 0;
  const int desired_h = 44 + line1_h + line2_h + 14;

  if (desired_w != width_ || desired_h != height_) {
    if (hwnd_ != nullptr) {
      RECT rc = {};
      GetWindowRect(hwnd_, &rc);
      const int center_x = (rc.left + rc.right) / 2;
      width_ = desired_w;
      height_ = desired_h;
      int new_x = center_x - width_ / 2;
      int new_y = rc.top;
      ClampToVirtualScreen(new_x, new_y);
      SetWindowPos(hwnd_, HWND_TOPMOST, new_x, new_y, width_, height_,
                   SWP_NOACTIVATE);
    } else {
      width_ = desired_w;
      height_ = desired_h;
    }
  }

  UpdateToolbarButtons();
  if (visible_) {
    RenderLayered();
  }
}

void DesktopLyricsWindow::RenderLayered() {
  if (hwnd_ == nullptr || !gdiplus_started_) return;

  HDC screen_dc = GetDC(nullptr);
  HDC mem_dc = CreateCompatibleDC(screen_dc);

  BITMAPINFO bmi = {};
  bmi.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
  bmi.bmiHeader.biWidth = width_;
  bmi.bmiHeader.biHeight = -height_;
  bmi.bmiHeader.biPlanes = 1;
  bmi.bmiHeader.biBitCount = 32;
  bmi.bmiHeader.biCompression = BI_RGB;

  void* bits = nullptr;
  HBITMAP dib =
      CreateDIBSection(screen_dc, &bmi, DIB_RGB_COLORS, &bits, nullptr, 0);
  if (dib == nullptr) {
    DeleteDC(mem_dc);
    ReleaseDC(nullptr, screen_dc);
    return;
  }

  HGDIOBJ old_bmp = SelectObject(mem_dc, dib);

  {
    Gdiplus::Graphics g(mem_dc);
    g.SetSmoothingMode(Gdiplus::SmoothingModeAntiAlias);
    g.SetTextRenderingHint(Gdiplus::TextRenderingHintAntiAliasGridFit);
    g.Clear(Gdiplus::Color(0, 0, 0, 0));

    // When unlocked and hovered, draw translucent frosted pill + mini controls.
    if (!locked_ && hovered_) {
      Gdiplus::GraphicsPath bg_path;
      AddRoundedRectPath(
          bg_path,
          Gdiplus::RectF(2.0f, 2.0f, static_cast<float>(width_ - 4),
                         static_cast<float>(height_ - 4)),
          16.0f);
      Gdiplus::SolidBrush bg_brush(Gdiplus::Color(155, 18, 20, 26));
      g.FillPath(&bg_brush, &bg_path);
      Gdiplus::Pen border_pen(Gdiplus::Color(85, 255, 255, 255), 1.0f);
      g.DrawPath(&border_pen, &bg_path);

      Gdiplus::FontFamily ui_family(L"Microsoft YaHei UI");
      Gdiplus::Font ui_font(&ui_family, 11.5f, Gdiplus::FontStyleRegular,
                            Gdiplus::UnitPixel);
      Gdiplus::StringFormat btn_fmt;
      btn_fmt.SetAlignment(Gdiplus::StringAlignmentCenter);
      btn_fmt.SetLineAlignment(Gdiplus::StringAlignmentCenter);

      for (size_t i = 0; i < buttons_.size(); ++i) {
        const auto& btn = buttons_[i];
        Gdiplus::RectF r(static_cast<float>(btn.rect.left),
                         static_cast<float>(btn.rect.top),
                         static_cast<float>(btn.rect.right - btn.rect.left),
                         static_cast<float>(btn.rect.bottom - btn.rect.top));
        if (static_cast<int>(i) == hovered_button_) {
          Gdiplus::GraphicsPath pill;
          AddRoundedRectPath(pill, r, 6.0f);
          Gdiplus::SolidBrush hover_brush(Gdiplus::Color(95, 255, 255, 255));
          g.FillPath(&hover_brush, &pill);
        }
        Gdiplus::SolidBrush text_brush(Gdiplus::Color(240, 245, 247, 252));
        g.DrawString(btn.label.c_str(), -1, &ui_font, r, &btn_fmt, &text_brush);
      }
    }

    Gdiplus::FontFamily lyric_family(L"Microsoft YaHei UI");
    if (!lyric_family.IsAvailable()) {
      // Fallback handled by generic sans-serif if YaHei UI is absent.
    }
    const Gdiplus::FontFamily* family_ptr =
        lyric_family.IsAvailable() ? &lyric_family
                                   : Gdiplus::FontFamily::GenericSansSerif();

    const float pad_x = 20.0f;
    const float content_w = static_cast<float>(width_) - pad_x * 2.0f;
    const float primary_y = 38.0f;
    const float primary_h = static_cast<float>(font_size_ * 1.45);
    DrawOutlinedCenteredText(
        g, primary_text_, *family_ptr, Gdiplus::FontStyleBold,
        static_cast<float>(font_size_),
        Gdiplus::RectF(pad_x, primary_y, content_w, primary_h),
        Gdiplus::Color(255, 255, 252, 244),
        Gdiplus::Color(255, 232, 198, 138), 3.4f);

    if (two_lines_ && !secondary_text_.empty()) {
      const float sec_size = std::max(14.0f, static_cast<float>(font_size_ * 0.64));
      const float sec_y = primary_y + primary_h + 2.0f;
      const float sec_h = sec_size * 1.45f;
      DrawOutlinedCenteredText(
          g, secondary_text_, *family_ptr, Gdiplus::FontStyleRegular, sec_size,
          Gdiplus::RectF(pad_x, sec_y, content_w, sec_h),
          Gdiplus::Color(242, 242, 246, 252),
          Gdiplus::Color(232, 215, 222, 234), 2.5f);
    }
  }

  POINT src_pt = {0, 0};
  SIZE wnd_size = {width_, height_};
  BLENDFUNCTION blend = {};
  blend.BlendOp = AC_SRC_OVER;
  blend.SourceConstantAlpha = 255;
  blend.AlphaFormat = AC_SRC_ALPHA;

  UpdateLayeredWindow(hwnd_, screen_dc, nullptr, &wnd_size, mem_dc, &src_pt, 0,
                      &blend, ULW_ALPHA);

  SelectObject(mem_dc, old_bmp);
  DeleteObject(dib);
  DeleteDC(mem_dc);
  ReleaseDC(nullptr, screen_dc);
}

LRESULT CALLBACK DesktopLyricsWindow::WndProc(HWND hwnd, UINT message,
                                              WPARAM wparam, LPARAM lparam) {
  if (message == WM_NCCREATE) {
    auto* cs = reinterpret_cast<CREATESTRUCTW*>(lparam);
    auto* self = static_cast<DesktopLyricsWindow*>(cs->lpCreateParams);
    SetWindowLongPtrW(hwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(self));
    self->hwnd_ = hwnd;
    return DefWindowProcW(hwnd, message, wparam, lparam);
  }
  auto* self = reinterpret_cast<DesktopLyricsWindow*>(
      GetWindowLongPtrW(hwnd, GWLP_USERDATA));
  if (self != nullptr) {
    return self->HandleMessage(message, wparam, lparam);
  }
  return DefWindowProcW(hwnd, message, wparam, lparam);
}

LRESULT DesktopLyricsWindow::HandleMessage(UINT message, WPARAM wparam,
                                           LPARAM lparam) {
  switch (message) {
    case WM_MOUSEACTIVATE:
      return MA_NOACTIVATE;
    case WM_NCHITTEST:
      return locked_ ? HTTRANSPARENT : HTCLIENT;
    case WM_MOUSEMOVE: {
      if (locked_) return 0;
      if (!tracking_mouse_) {
        TRACKMOUSEEVENT tme = {};
        tme.cbSize = sizeof(TRACKMOUSEEVENT);
        tme.dwFlags = TME_LEAVE;
        tme.hwndTrack = hwnd_;
        TrackMouseEvent(&tme);
        tracking_mouse_ = true;
      }
      const int x = GET_X_LPARAM(lparam);
      const int y = GET_Y_LPARAM(lparam);
      const bool prev_hover = hovered_;
      hovered_ = true;
      const int btn = HitTestButton(x, y);
      if (!prev_hover || btn != hovered_button_) {
        hovered_button_ = btn;
        RenderLayered();
      }
      SetCursor(LoadCursor(nullptr, btn >= 0 ? IDC_HAND : IDC_SIZEALL));
      return 0;
    }
    case WM_MOUSELEAVE: {
      tracking_mouse_ = false;
      if (hovered_ || hovered_button_ != -1) {
        hovered_ = false;
        hovered_button_ = -1;
        RenderLayered();
      }
      return 0;
    }
    case WM_LBUTTONDOWN: {
      if (locked_) return 0;
      const int x = GET_X_LPARAM(lparam);
      const int y = GET_Y_LPARAM(lparam);
      const int btn = HitTestButton(x, y);
      if (btn >= 0) {
        const std::string action = buttons_[btn].action;
        if (action == "lock") {
          SetLocked(true);
          if (action_callback_) action_callback_("lock", 0, 0, true);
        } else if (action == "close") {
          Hide();
          if (action_callback_) action_callback_("close", 0, 0, locked_);
        } else if (action_callback_) {
          action_callback_(action, 0, 0, locked_);
        }
        return 0;
      }
      // Smooth native OS window drag anywhere outside toolbar buttons!
      ReleaseCapture();
      SendMessageW(hwnd_, WM_NCLBUTTONDOWN, HTCAPTION, 0);
      RECT rc = {};
      if (GetWindowRect(hwnd_, &rc)) {
        has_custom_pos_ = true;
        if (action_callback_) {
          action_callback_("position", static_cast<double>(rc.left),
                           static_cast<double>(rc.top), locked_);
        }
      }
      return 0;
    }
    case WM_DESTROY:
      visible_ = false;
      return 0;
  }
  return DefWindowProcW(hwnd_, message, wparam, lparam);
}
