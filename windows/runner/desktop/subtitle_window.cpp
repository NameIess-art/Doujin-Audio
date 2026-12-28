#include "subtitle_window.h"
#include <flutter_windows.h>
#include <algorithm>
#include <cmath>
#include <cstring>
#include <stdexcept>
#include <winrt/base.h>

namespace {
constexpr UINT kTextFlags = DT_CENTER | DT_WORDBREAK | DT_EDITCONTROL | DT_NOPREFIX;
constexpr UINT kSourceFlags = DT_LEFT | DT_SINGLELINE | DT_END_ELLIPSIS | DT_NOPREFIX;
constexpr int kGroupSpacingDip = 8;
constexpr UINT_PTR kResizePaintTimer = 1;
constexpr UINT kResizePaintIntervalMs = 16;
#ifdef _DEBUG
constexpr auto kSubtitleSettingsKey = L"Software\\DoujinAudio\\Debug";
#else
constexpr auto kSubtitleSettingsKey = L"Software\\DoujinAudio";
#endif

struct SubtitleWindowPlacementV1 {
  LONG x = 0;
  LONG y = 0;
  LONG width = 0;
  UINT dpi = 96;
};

constexpr uint32_t kSubtitlePlacementVersion = 2;
constexpr uint32_t kSubtitlePlacementFlagBottomAnchored = 1u << 0;

struct SubtitleWindowPlacement {
  LONG x = 0;
  LONG y = 0;
  LONG width = 0;
  UINT dpi = 96;
  uint32_t version = kSubtitlePlacementVersion;
  uint32_t flags = 0;
  LONG anchor_y = 0;
};
static_assert(sizeof(SubtitleWindowPlacement) > sizeof(SubtitleWindowPlacementV1));

// Leave spare DIB space during live resize, then shrink oversized buffers.
int SurfaceCapacity(int size, int capacity, int growth, int min_shrink, bool resizing) {
  if (size > capacity) return std::max(size, capacity + std::max(growth, capacity / 4));
  if (!resizing && capacity > min_shrink && size * 4 < capacity) return size * 2;
  return capacity;
}

void ReleaseDib(HDC& dc, HBITMAP& bitmap, HGDIOBJ& previous, DWORD*& pixels) {
  if (previous) SelectObject(dc, previous);
  if (bitmap) DeleteObject(bitmap);
  if (dc) DeleteDC(dc);
  dc = nullptr;
  bitmap = nullptr;
  previous = nullptr;
  pixels = nullptr;
}

bool CreateDib(HDC screen, int width, int rows, HDC& dc, HBITMAP& bitmap,
               HGDIOBJ& previous, DWORD*& pixels) {
  BITMAPINFO info{};
  info.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
  info.bmiHeader.biWidth = width;
  info.bmiHeader.biHeight = -rows;
  info.bmiHeader.biPlanes = 1;
  info.bmiHeader.biBitCount = 32;
  info.bmiHeader.biCompression = BI_RGB;
  dc = CreateCompatibleDC(screen);
  bitmap = CreateDIBSection(screen, &info, DIB_RGB_COLORS,
                            reinterpret_cast<void**>(&pixels), nullptr, 0);
  if (!dc || !bitmap) return false;
  previous = SelectObject(dc, bitmap);
  if (previous == HGDI_ERROR) previous = nullptr;
  return previous != nullptr;
}

// Exact integer division by 255 for all x in [0, 65534].
inline DWORD Div255(DWORD x) { return (x + 1 + (x >> 8)) >> 8; }

UINT SafeWindowDpi(HWND window) {
  const UINT dpi = window ? GetDpiForWindow(window) : 0;
  return dpi > 0 ? dpi : 96;
}

UINT SafeMonitorDpi(HMONITOR monitor) {
  UINT dpi = monitor ? FlutterDesktopGetDpiForMonitor(monitor) : 0;
  if (dpi == 0) dpi = GetDpiForSystem();
  return dpi > 0 ? dpi : 96;
}

COLORREF ParseColor(const std::string& value, COLORREF previous) {
  try {
    const auto hex = value.empty() || value[0] != '#' ? value : value.substr(1);
    const auto rgb = std::stoul(hex, nullptr, 16);
    return RGB((rgb >> 16) & 255, (rgb >> 8) & 255, rgb & 255);
  } catch (...) { return previous; }
}

double Luminance(COLORREF color) {
  const auto linear = [](BYTE channel) {
    const double c = channel / 255.0;
    return c <= 0.04045 ? c / 12.92 : std::pow((c + 0.055) / 1.055, 2.4);
  };
  return 0.2126 * linear(GetRValue(color)) + 0.7152 * linear(GetGValue(color))
      + 0.0722 * linear(GetBValue(color));
}

COLORREF SubtitleBorderColor(COLORREF background) {
  // Match appReadableOnColor's 4.5:1 contrast and intermediate black fallback.
  constexpr COLORREF ink = RGB(24, 25, 29);
  const double light = Luminance(background) + 0.05;
  if (light >= 4.5 * (Luminance(ink) + 0.05)) return ink;
  return 1.05 / light >= 4.5 ? RGB(255, 255, 255) : RGB(0, 0, 0);
}

bool ContainsKana(const std::wstring& text) {
  for (const wchar_t ch : text) {
    if ((ch >= 0x3040 && ch <= 0x30FF) ||
        (ch >= 0x31F0 && ch <= 0x31FF) ||
        (ch >= 0xFF66 && ch <= 0xFF9F)) {
      return true;
    }
  }
  return false;
}

bool EntriesContainKana(const std::vector<SubtitleWindow::Entry>& entries) {
  return std::any_of(entries.begin(), entries.end(), [](const SubtitleWindow::Entry& entry) {
    return ContainsKana(entry.text) || ContainsKana(entry.source);
  });
}

const wchar_t* ResolveSubtitleFontFamily(
    const std::wstring& family,
    const std::string& language,
    bool has_kana) {
  if (family.empty() || family == L"sans-serif") {
    if (language == "ja") return L"Yu Gothic UI";
    if (language == "zh") return L"Microsoft YaHei UI";
    if (language.empty()) {
      const LANGID primary = PRIMARYLANGID(GetUserDefaultUILanguage());
      if (primary == LANG_JAPANESE) return L"Yu Gothic UI";
      if (primary == LANG_CHINESE) return L"Microsoft YaHei UI";
    }
    return has_kana ? L"Yu Gothic UI" : L"Segoe UI";
  }
  if (family == L"serif") return L"Times New Roman";
  if (family == L"monospace") return L"Consolas";
  return family.c_str();
}

DWORD BlendAndScalePremul(DWORD outer, DWORD inner, double inner_cov, double outer_cov) {
  if (outer_cov <= 0.0) return 0;
  if (outer_cov == 1.0) {
    if (inner_cov == 1.0) return inner;
    if (inner_cov == 0.0) return outer;
  }
  const auto blend_channel = [&](int shift) -> DWORD {
    const double o = static_cast<double>((outer >> shift) & 255);
    const double i = static_cast<double>((inner >> shift) & 255);
    const double mixed = (o + (i - o) * inner_cov) * outer_cov;
    return static_cast<DWORD>(std::clamp(std::lround(mixed), 0L, 255L));
  };
  return (blend_channel(24) << 24)
      | (blend_channel(16) << 16)
      | (blend_channel(8) << 8)
      | blend_channel(0);
}
}

SubtitleWindow::SubtitleWindow(HINSTANCE instance) : instance_(instance) {}
SubtitleWindow::~SubtitleWindow() {
  if (window_) {
    CancelResizePaintTimer();
    SavePlacement();
    DestroyWindow(window_);
  }
  ReleaseSurface();
  if (font_) DeleteObject(font_);
  if (source_font_) DeleteObject(source_font_);
}
bool SubtitleWindow::EnsureWindow() {
  if (window_) return true;
  WNDCLASSW wc{};
  wc.lpfnWndProc = WndProc;
  wc.hInstance = instance_;
  wc.lpszClassName = L"DoujinAudioSubtitle";
  wc.hCursor = LoadCursor(nullptr, IDC_SIZEALL);
  RegisterClassW(&wc);
  RECT area{};
  SystemParametersInfo(SPI_GETWORKAREA, 0, &area, 0);
  const UINT default_dpi = SafeMonitorDpi(
      MonitorFromRect(&area, MONITOR_DEFAULTTONEAREST));
  const double scale = default_dpi / 96.0;
  const LONG margin_bottom = static_cast<LONG>(std::lround(100 * scale));
  const LONG margin_total = static_cast<LONG>(std::lround(100 * scale));
  const LONG min_width = static_cast<LONG>(std::lround(160 * scale));
  const LONG max_width = static_cast<LONG>(std::lround(600 * scale));
  const LONG work_width = area.right - area.left;
  LONG initial_width = std::max<LONG>(min_width,
      std::min<LONG>(max_width, work_width - margin_total));
  LONG initial_height = BaselineHeight(default_dpi);
  LONG initial_x = area.left + std::max<LONG>(0, (work_width - initial_width) / 2);
  LONG initial_y = std::clamp<LONG>(
      area.bottom - initial_height - margin_bottom,
      area.top,
      std::max<LONG>(area.top, area.bottom - initial_height));
  LoadPlacement(initial_x, initial_y, initial_width, initial_height);
  window_ = CreateWindowExW(WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE | WS_EX_LAYERED,
      wc.lpszClassName, L"Doujin Audio subtitles", WS_POPUP,
      initial_x, initial_y, initial_width, initial_height,
      nullptr, nullptr, instance_, this);
  return window_ != nullptr;
}
int SubtitleWindow::HorizontalPadding(double scale) const {
  return static_cast<int>(std::lround((20.0 + border_depth_ * 4.0) * scale));
}
int SubtitleWindow::VerticalPadding(double scale) const {
  return static_cast<int>(std::lround((10.0 + border_depth_ * 4.0) * scale));
}
int SubtitleWindow::SourceHorizontalInset(double scale) const {
  const double radius = std::min(font_size_ * 0.9, 24.0) * scale;
  const double pad_x = HorizontalPadding(scale);
  if (radius <= pad_x) return 0;
  return static_cast<int>(std::lround((radius - pad_x) * 0.45));
}
LONG SubtitleWindow::BaselineHeight(UINT dpi) const {
  const double scale = dpi / 96.0;
  const LONG line_height = static_cast<LONG>(std::lround(font_size_ * 1.4 * scale));
  const LONG min_height = static_cast<LONG>(std::lround(44.0 * scale));
  return std::max<LONG>(min_height, line_height + 2 * VerticalPadding(scale));
}
void SubtitleWindow::SavePlacement() {
  if (!window_ || !placement_dirty_) return;
  RECT bounds{};
  if (!GetWindowRect(window_, &bounds)) return;
  if (!has_anchor_) SyncAnchorFromBounds(bounds);
  LONG anchor_y = has_anchor_
      ? anchor_edge_y_
      : (bottom_anchored_ ? bounds.bottom : bounds.top);
  MONITORINFO monitor{sizeof(MONITORINFO)};
  const HMONITOR target_monitor =
      MonitorFromWindow(window_, MONITOR_DEFAULTTONEAREST);
  if (target_monitor && GetMonitorInfo(target_monitor, &monitor)) {
    anchor_y = std::clamp<LONG>(anchor_y, monitor.rcWork.top, monitor.rcWork.bottom);
  }
  SubtitleWindowPlacement placement{};
  placement.x = bounds.left;
  placement.y = bounds.top;
  placement.width = bounds.right - bounds.left;
  placement.dpi = SafeWindowDpi(window_);
  placement.version = kSubtitlePlacementVersion;
  placement.flags = bottom_anchored_ ? kSubtitlePlacementFlagBottomAnchored : 0u;
  placement.anchor_y = anchor_y;
  HKEY key = nullptr;
  if (RegCreateKeyExW(HKEY_CURRENT_USER, kSubtitleSettingsKey, 0, nullptr, 0,
                      KEY_SET_VALUE, nullptr, &key, nullptr) == ERROR_SUCCESS) {
    RegSetValueExW(key, L"SubtitleWindowPlacement", 0, REG_BINARY,
                   reinterpret_cast<const BYTE*>(&placement), sizeof(placement));
    RegCloseKey(key);
    placement_dirty_ = false;
  }
}
void SubtitleWindow::LoadPlacement(LONG& x, LONG& y, LONG& width, LONG& height) {
  SubtitleWindowPlacement saved{};
  DWORD bytes = sizeof(saved);
  if (RegGetValueW(HKEY_CURRENT_USER, kSubtitleSettingsKey,
                   L"SubtitleWindowPlacement", RRF_RT_REG_BINARY, nullptr,
                   &saved, &bytes) != ERROR_SUCCESS ||
      saved.width <= 0) {
    return;
  }
  const bool is_v1 = bytes == sizeof(SubtitleWindowPlacementV1);
  const bool is_v2 = bytes == sizeof(SubtitleWindowPlacement) &&
      saved.version == kSubtitlePlacementVersion;
  if (!is_v1 && !is_v2) {
    return;
  }
  const bool saved_bottom_anchored =
      is_v2 && (saved.flags & kSubtitlePlacementFlagBottomAnchored) != 0;
  const POINT anchor{
      saved.x + saved.width / 2,
      saved_bottom_anchored ? (saved.anchor_y - 1) : saved.y};
  MONITORINFO monitor{sizeof(MONITORINFO)};
  HMONITOR target_monitor = MonitorFromPoint(anchor, MONITOR_DEFAULTTONEAREST);
  if (!target_monitor || !GetMonitorInfo(target_monitor, &monitor)) return;
  const auto& area = monitor.rcWork;
  const UINT target_dpi = SafeMonitorDpi(target_monitor);
  const double target_scale = target_dpi / 96.0;
  const UINT saved_dpi = saved.dpi > 0 ? saved.dpi : 96;
  const LONG target_min_width = static_cast<LONG>(std::lround(160 * target_scale));
  const LONG scaled_width = MulDiv(saved.width, target_dpi, saved_dpi);
  const LONG work_width = std::max<LONG>(target_min_width, area.right - area.left);
  width = std::clamp<LONG>(scaled_width, target_min_width, work_width);
  height = std::min<LONG>(
      std::max<LONG>(1, area.bottom - area.top),
      BaselineHeight(target_dpi));
  const LONG max_x = std::max<LONG>(area.left, area.right - width);
  const LONG max_y = std::max<LONG>(area.top, area.bottom - height);
  x = std::clamp<LONG>(saved.x, area.left, max_x);
  if (is_v2) {
    const LONG desired_top = saved_bottom_anchored
        ? (saved.anchor_y - height)
        : saved.anchor_y;
    y = std::clamp<LONG>(desired_top, area.top, max_y);
    bottom_anchored_ = saved_bottom_anchored;
    anchor_edge_y_ = bottom_anchored_ ? (y + height) : y;
    has_anchor_ = true;
  } else {
    y = std::clamp<LONG>(saved.y, area.top, max_y);
    const LONG mid_window = y + height / 2;
    const LONG mid_work = (area.top + area.bottom) / 2;
    bottom_anchored_ = mid_window >= mid_work;
    anchor_edge_y_ = bottom_anchored_ ? (y + height) : y;
    has_anchor_ = true;
  }
}
bool SubtitleWindow::HasContent() const {
  return has_cues_ || std::any_of(entries_.begin(), entries_.end(),
      [](const Entry& entry) { return !entry.source.empty(); });
}
void SubtitleWindow::SyncHitTesting() {
  // A layered window needs WS_EX_TRANSPARENT to pass input to other processes.
  const bool empty = !HasContent();
  const LONG_PTR style = GetWindowLongPtrW(window_, GWL_EXSTYLE);
  const LONG_PTR next = empty ? style | WS_EX_TRANSPARENT : style & ~WS_EX_TRANSPARENT;
  if (next != style) SetWindowLongPtrW(window_, GWL_EXSTYLE, next);
}

void SubtitleWindow::SyncAnchorFromBounds(const RECT& bounds) {
  if (!window_) return;
  MONITORINFO monitor{sizeof(MONITORINFO)};
  const HMONITOR target_monitor =
      MonitorFromWindow(window_, MONITOR_DEFAULTTONEAREST);
  if (!target_monitor || !GetMonitorInfo(target_monitor, &monitor)) return;
  const auto& area = monitor.rcWork;
  const LONG mid_window = (bounds.top + bounds.bottom) / 2;
  const LONG mid_work = (area.top + area.bottom) / 2;
  bottom_anchored_ = mid_window >= mid_work;
  anchor_edge_y_ = bottom_anchored_ ? bounds.bottom : bounds.top;
  has_anchor_ = true;
}

void SubtitleWindow::PresentNow() {
  if (!window_) return;
  HDC screen = GetDC(nullptr);
  if (!screen) {
    InvalidateRect(window_, nullptr, FALSE);
    return;
  }
  Paint(screen);
  ReleaseDC(nullptr, screen);
  ValidateRect(window_, nullptr);
}

double SubtitleWindow::CurrentLogicalWidth() const {
  if (window_) {
    RECT bounds{};
    if (GetWindowRect(window_, &bounds)) {
      const UINT dpi = SafeWindowDpi(window_);
      const double logical =
          static_cast<double>(bounds.right - bounds.left) * 96.0 / dpi;
      return std::max(160.0, logical);
    }
  }
  SubtitleWindowPlacement saved{};
  DWORD bytes = sizeof(saved);
  if (RegGetValueW(HKEY_CURRENT_USER, kSubtitleSettingsKey,
                   L"SubtitleWindowPlacement", RRF_RT_REG_BINARY, nullptr,
                   &saved, &bytes) == ERROR_SUCCESS &&
      saved.width > 0) {
    const bool is_v1 = bytes == sizeof(SubtitleWindowPlacementV1);
    const bool is_v2 = bytes == sizeof(SubtitleWindowPlacement) &&
        saved.version == kSubtitlePlacementVersion;
    if (is_v1 || is_v2) {
      const bool saved_bottom_anchored =
          is_v2 && (saved.flags & kSubtitlePlacementFlagBottomAnchored) != 0;
      const POINT anchor{
          saved.x + saved.width / 2,
          saved_bottom_anchored ? (saved.anchor_y - 1) : saved.y};
      MONITORINFO monitor{sizeof(MONITORINFO)};
      HMONITOR target_monitor =
          MonitorFromPoint(anchor, MONITOR_DEFAULTTONEAREST);
      if (target_monitor && GetMonitorInfo(target_monitor, &monitor)) {
        const auto& area = monitor.rcWork;
        const UINT target_dpi = SafeMonitorDpi(target_monitor);
        const double target_scale = target_dpi / 96.0;
        const UINT saved_dpi = saved.dpi > 0 ? saved.dpi : 96;
        const LONG target_min_width =
            static_cast<LONG>(std::lround(160.0 * target_scale));
        const LONG scaled_width = MulDiv(saved.width, target_dpi, saved_dpi);
        const LONG work_width =
            std::max<LONG>(target_min_width, area.right - area.left);
        const LONG clamped_width =
            std::clamp<LONG>(scaled_width, target_min_width, work_width);
        return std::max(160.0, static_cast<double>(clamped_width) / target_scale);
      }
    }
  }
  RECT area{};
  if (SystemParametersInfo(SPI_GETWORKAREA, 0, &area, 0) &&
      area.right > area.left) {
    const UINT default_dpi =
        SafeMonitorDpi(MonitorFromRect(&area, MONITOR_DEFAULTTONEAREST));
    const double scale = default_dpi / 96.0;
    const double work_width_dip =
        static_cast<double>(area.right - area.left) / scale;
    return std::max(160.0, std::min(600.0, work_width_dip - 100.0));
  }
  return 600.0;
}

bool SubtitleWindow::Show(bool visible) {
  if (visible) {
    if (!EnsureWindow()) return false;
    SyncHitTesting();
    if (!IsWindowVisible(window_)) {
      FitText();
      PresentNow();
    }
    ShowWindow(window_, SW_SHOWNOACTIVATE);
    SetWindowPos(window_, HWND_TOPMOST, 0, 0, 0, 0,
                 SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
    if (!surface_uploaded_) PresentNow();
    return true;
  } else {
    entries_.clear();
    has_cues_ = false;
    entries_have_kana_ = false;
    mask_ready_ = false;
    has_fitted_cue_ = false;
    measured_text_width_ = 0;
    measured_source_width_ = 0;
    if (!window_) return true;
    CancelResizePaintTimer();
    ShowWindow(window_, SW_HIDE);
    hovered_ = false;
    ReleaseSurface();
    std::vector<std::pair<int, int>>().swap(glyph_row_spans_);
    std::vector<uint8_t>().swap(shadow_row_non_zero_);
    std::vector<uint8_t>().swap(shadow_blur_h1_);
    std::vector<uint8_t>().swap(shadow_blur_a_);
    std::vector<uint8_t>().swap(shadow_blur_b_);
    std::vector<uint32_t>().swap(shadow_col_sums_);
    ClearStripCache();
    background_dirty_ = true;
    content_dirty_ = true;
    layout_dirty_ = false;
    painted_text_bounds_ = {};
    return true;
  }
}
void SubtitleWindow::Update(std::vector<Entry> entries) {
  for (auto& entry : entries) {
    const auto end = entry.source.find_last_not_of(L" ：:\t");
    entry.source.erase(end == std::wstring::npos ? 0 : end + 1);
  }
  if (entries_ == entries) return;
  const bool had_content = HasContent();
  entries_ = std::move(entries);
  mask_ready_ = false;
  has_cues_ = std::any_of(entries_.begin(), entries_.end(),
      [](const Entry& entry) { return !entry.text.empty(); });
  entries_have_kana_ = EntriesContainKana(entries_);
  // A change in whole-window alpha must also update pixels outside the text bounds.
  if (had_content != HasContent()) surface_uploaded_ = false;
  measured_text_width_ = 0;
  measured_source_width_ = 0;
  content_dirty_ = true;
  layout_dirty_ = true;
  if (!window_ || !IsWindowVisible(window_)) return;
  SyncHitTesting();
  InvalidateRect(window_, nullptr, FALSE);
}
void SubtitleWindow::Style(const flutter::EncodableMap& style) {
  // Validate the whole numeric patch before mutating state or converting to
  // integer pixels: clamp does not make NaN safe for floating-to-integer casts.
  for (const auto key : {"fontSize", "backgroundOpacity", "borderDepth"}) {
    const auto found = style.find(flutter::EncodableValue(key));
    if (found == style.end()) continue;
    const auto number = std::get_if<double>(&found->second);
    if (!number || !std::isfinite(*number)) throw std::invalid_argument(key);
  }
  const auto old_family = family_;
  const auto old_language = language_;
  const auto old_size = font_size_, old_border = border_depth_;
  const auto old_text = text_color_, old_background = background_;
  const auto old_opacity = opacity_;
  for (const auto& [key, value] : style) {
    const auto name = std::get_if<std::string>(&key);
    if (!name) continue;
    if (*name == "fontSize") {
      if (const auto number = std::get_if<double>(&value)) font_size_ = std::clamp(*number, 10.0, 100.0);
    } else if (*name == "backgroundOpacity") {
      if (const auto number = std::get_if<double>(&value)) {
        opacity_ = static_cast<BYTE>(std::lround(std::clamp(*number, 0.0, 1.0) * 255.0));
      }
    } else if (*name == "borderDepth") {
      if (const auto number = std::get_if<double>(&value)) border_depth_ = std::clamp(*number, 0.0, 8.0);
    } else if (const auto text = std::get_if<std::string>(&value)) {
      if (*name == "fontFamily") family_ = winrt::to_hstring(*text);
      if (*name == "language") language_ = *text;
      if (*name == "textColor") text_color_ = ParseColor(*text, text_color_);
      if (*name == "backgroundColor") background_ = ParseColor(*text, background_);
    }
  }
  const bool layout_changed = old_family != family_ || old_language != language_
      || old_size != font_size_ || old_border != border_depth_;
  const bool background_changed = old_size != font_size_ || old_border != border_depth_
      || old_background != background_ || old_opacity != opacity_;
  if (!layout_changed && !background_changed && old_text == text_color_) return;
  if (layout_changed) {
    mask_ready_ = false;
    has_fitted_cue_ = false;
    measured_text_width_ = 0;
    measured_source_width_ = 0;
    layout_dirty_ = true;
  }
  background_dirty_ = background_dirty_ || background_changed;
  content_dirty_ = true;
  if (!window_ || !IsWindowVisible(window_)) return;
  InvalidateRect(window_, nullptr, FALSE);
}
void SubtitleWindow::CancelResizePaintTimer() {
  if (resize_paint_timer_) KillTimer(window_, kResizePaintTimer);
  resize_paint_timer_ = false;
  resize_paint_pending_ = false;
}

void SubtitleWindow::FitText() {
  if (!window_ || fitting_text_ || resizing_) return;
  fitting_text_ = true;
  RECT bounds{}; GetWindowRect(window_, &bounds);
  MONITORINFO monitor{sizeof(MONITORINFO)};
  const HMONITOR target_monitor =
      MonitorFromWindow(window_, MONITOR_DEFAULTTONEAREST);
  if (!target_monitor || !GetMonitorInfo(target_monitor, &monitor) ||
      monitor.rcWork.bottom <= monitor.rcWork.top ||
      monitor.rcWork.right <= monitor.rcWork.left) {
    fitting_text_ = false;
    return;
  }
  const auto& area = monitor.rcWork;
  const UINT dpi = SafeWindowDpi(window_);
  const double scale = dpi / 96.0;
  const int pad_x = HorizontalPadding(scale);
  const int pad_y = VerticalPadding(scale);
  if (!EnsureFont(dpi)) {
    fitting_text_ = false;
    return;
  }
  const LONG work_width = std::max<LONG>(1, area.right - area.left);
  const LONG min_width = std::min<LONG>(
      work_width, static_cast<LONG>(std::lround(160.0 * scale)));
  const LONG current_width = bounds.right - bounds.left;
  const LONG clamped_width = std::clamp<LONG>(current_width, min_width, work_width);
  if (clamped_width != current_width) {
    mask_ready_ = false;
    has_fitted_cue_ = false;
    measured_text_width_ = 0;
    measured_source_width_ = 0;
    background_dirty_ = true;
    content_dirty_ = true;
  }
  const int text_width = std::max(1L, clamped_width - 2 * pad_x);
  const int source_inset = SourceHorizontalInset(scale);
  const int source_width = std::max(1, text_width - 2 * source_inset);
  int text_height = 0;
  if (!entries_.empty()) {
    text_height = measured_text_height_;
    if (text_width != measured_text_width_ || source_width != measured_source_width_) {
      HDC dc = GetDC(window_);
      if (!dc) {
        fitting_text_ = false;
        return;
      }
      text_height = MeasureText(dc, text_width, source_width, dpi);
      ReleaseDC(window_, dc);
    }
  } else {
    measured_entries_.clear();
    measured_text_height_ = 0;
    measured_text_width_ = text_width;
    measured_source_width_ = source_width;
  }
  const LONG baseline_height = BaselineHeight(dpi);
  // Between cues (after at least one real cue has laid out at the current style
  // and width), keep the previous cue height unless source labels need more room.
  const LONG minimum_height = (!has_cues_ && has_fitted_cue_)
      ? (bounds.bottom - bounds.top)
      : baseline_height;
  const LONG desired_height = text_height > 0
      ? std::max<LONG>(minimum_height, text_height + 2 * pad_y)
      : minimum_height;
  const LONG height = std::min<LONG>(area.bottom - area.top, desired_height);
  const LONG max_left = std::max<LONG>(area.left, area.right - clamped_width);
  const LONG max_top = std::max<LONG>(area.top, area.bottom - height);
  const LONG left = std::clamp<LONG>(bounds.left, area.left, max_left);
  if (!has_anchor_) SyncAnchorFromBounds(bounds);
  const LONG desired_top = bottom_anchored_
      ? (anchor_edge_y_ - height)
      : anchor_edge_y_;
  const LONG top = std::clamp<LONG>(desired_top, area.top, max_top);
  if (left != bounds.left || top != bounds.top ||
      clamped_width != current_width || height != bounds.bottom - bounds.top) {
    SetWindowPos(window_, nullptr, left, top, clamped_width,
        height, SWP_NOACTIVATE | SWP_NOZORDER);
  }
  if (has_cues_) has_fitted_cue_ = true;
  fitting_text_ = false;
  layout_dirty_ = false;
}

int SubtitleWindow::MeasureText(HDC dc, int width, int source_width, UINT dpi) {
  if (width != measured_text_width_ || source_width != measured_source_width_) {
    mask_ready_ = false;
    auto previous = SelectObject(dc, font_);
    measured_entries_.clear();
    measured_entries_.reserve(entries_.size());
    measured_text_height_ = 0;
    const auto height = [dc](const std::wstring& value, int box_width, HFONT font, UINT flags) -> LONG {
      if (value.empty()) return 0;
      SelectObject(dc, font);
      RECT bounds{0, 0, box_width, 0};
      DrawTextW(dc, value.c_str(), -1, &bounds, flags | DT_CALCRECT);
      return bounds.bottom;
    };
    for (const auto& entry : entries_) {
      const auto source = height(entry.source, source_width, source_font_, kSourceFlags & ~DT_END_ELLIPSIS);
      const auto text = height(entry.text, width, font_, kTextFlags);
      const LONG gap = measured_text_height_ > 0 && (source > 0 || text > 0)
          ? MulDiv(kGroupSpacingDip, dpi, 96) : 0;
      measured_entries_.push_back({gap, source, text});
      measured_text_height_ += gap + source + text;
    }
    SelectObject(dc, previous);
    measured_text_width_ = width;
    measured_source_width_ = source_width;
  }
  return measured_text_height_;
}

bool SubtitleWindow::EnsureFont(UINT dpi) {
  const int height = static_cast<int>(std::lround(font_size_ * dpi / 96.0));
  const std::wstring resolved_family =
      ResolveSubtitleFontFamily(family_, language_, entries_have_kana_);
  if (font_ && height == font_height_ && resolved_family == font_family_) {
    return true;
  }
  const auto create_font = [&resolved_family](int pixel_height) {
    return CreateFontW(-pixel_height, 0, 0, 0, FW_NORMAL, FALSE, FALSE, FALSE,
        DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, ANTIALIASED_QUALITY,
        DEFAULT_PITCH, resolved_family.c_str());
  };
  auto font = create_font(height);
  if (!font) return false;
  auto source_font = create_font(std::max(1, static_cast<int>(std::lround(height * 0.72))));
  if (!source_font) {
    DeleteObject(font);
    return false;
  }
  if (font_) DeleteObject(font_);
  if (source_font_) DeleteObject(source_font_);
  font_ = font;
  source_font_ = source_font;
  font_height_ = height;
  font_family_ = resolved_family;
  measured_text_width_ = 0;
  measured_source_width_ = 0;
  content_dirty_ = true;
  return true;
}
void SubtitleWindow::ReleaseMaskSurface() {
  mask_ready_ = false;
  ReleaseDib(mask_dc_, mask_bitmap_, previous_mask_bitmap_, coverage_);
  mask_capacity_width_ = mask_capacity_rows_ = 0;
}
void SubtitleWindow::ReleaseSurface() {
  ReleaseMaskSurface();
  ReleaseDib(output_dc_, output_bitmap_, previous_output_bitmap_, pixels_);
  surface_width_ = surface_rows_ = 0;
  uploaded_width_ = uploaded_rows_ = 0;
  surface_capacity_width_ = surface_capacity_rows_ = 0;
  surface_uploaded_ = false;
  active_strip_cache_ = nullptr;
}
bool SubtitleWindow::EnsureSurface(HDC screen, int width, int rows) {
  const int capacity_width = SurfaceCapacity(width, surface_capacity_width_, 64, 512, resizing_);
  const int capacity_rows = SurfaceCapacity(rows, surface_capacity_rows_, 64, 384, resizing_);
  const bool realloc_output = !output_dc_ || !output_bitmap_
      || capacity_width != surface_capacity_width_
      || capacity_rows != surface_capacity_rows_;
  if (!realloc_output && width == surface_width_ && rows == surface_rows_) {
    return true;
  }
  if (realloc_output) {
    ReleaseDib(output_dc_, output_bitmap_, previous_output_bitmap_, pixels_);
    surface_width_ = surface_rows_ = 0;
    surface_capacity_width_ = surface_capacity_rows_ = 0;
    surface_uploaded_ = false;

    if (!CreateDib(screen, capacity_width, capacity_rows, output_dc_, output_bitmap_,
                   previous_output_bitmap_, pixels_)) {
      ReleaseSurface();
      return false;
    }
    surface_capacity_width_ = capacity_width;
    surface_capacity_rows_ = capacity_rows;
  }
  mask_ready_ = false;
  surface_width_ = width;
  surface_rows_ = rows;
  background_dirty_ = content_dirty_ = true;
  return true;
}
bool SubtitleWindow::EnsureMaskSurface(HDC screen, int width, int rows) {
  const int capacity_width = SurfaceCapacity(width, mask_capacity_width_, 32, 256, resizing_);
  const int capacity_rows = SurfaceCapacity(rows, mask_capacity_rows_, 32, 256, resizing_);
  if (mask_dc_ && mask_bitmap_
      && capacity_width == mask_capacity_width_
      && capacity_rows == mask_capacity_rows_) {
    return true;
  }
  ReleaseMaskSurface();
  if (!CreateDib(screen, capacity_width, capacity_rows, mask_dc_, mask_bitmap_,
                 previous_mask_bitmap_, coverage_)) {
    ReleaseMaskSurface();
    return false;
  }
  mask_capacity_width_ = capacity_width;
  mask_capacity_rows_ = capacity_rows;
  return true;
}
void SubtitleWindow::ClearStripCache() {
  for (auto& cache : unclamped_strip_cache_) cache.Clear();
  for (auto& cache : clamped_strip_cache_) cache.Clear();
  active_strip_cache_ = nullptr;
}

void SubtitleWindow::SyncHoverState() {
  if (!window_) return;
  POINT cursor{};
  RECT rect{};
  const bool inside = IsWindowVisible(window_) && GetCursorPos(&cursor) &&
      GetWindowRect(window_, &rect) && PtInRect(&rect, cursor) != FALSE;
  if (inside) {
    TRACKMOUSEEVENT tme{sizeof(tme), TME_LEAVE | TME_NONCLIENT, window_, 0};
    TrackMouseEvent(&tme);
  }
  if (hovered_ != inside) {
    hovered_ = inside;
    if (IsWindowVisible(window_)) {
      background_dirty_ = true;
      content_dirty_ = true;
      InvalidateRect(window_, nullptr, FALSE);
    }
  }
}

void SubtitleWindow::PaintBackground(DWORD* target, size_t stride, int width, int rows, double scale) {
  const bool fully_transparent_hover =
      hovered_ && opacity_ == 0 && border_depth_ <= 0.0;
  // Keep alpha >= 1 inside the rounded rectangle even at 0% opacity so
  // UpdateLayeredWindow does not turn the whole window click-through and
  // prevent dragging or resizing.
  const DWORD alpha = opacity_ == 0 ? 1 : opacity_;
  const DWORD red = Div255(GetRValue(background_) * alpha);
  const DWORD green = Div255(GetGValue(background_) * alpha);
  const DWORD blue = Div255(GetBValue(background_) * alpha);
  const DWORD background = (alpha << 24) | (red << 16) | (green << 8) | blue;
  // Use a dual-ring outline (dark outer + light inner) for transparent hover so
  // the drag/resize silhouette stays legible over both light and dark windows.
  const DWORD hover_outer_ring = 96u << 24;
  const DWORD hover_inner_ring = (112u << 24) | (112u << 16) | (112u << 8) | 112u;
  const COLORREF ink = SubtitleBorderColor(background_);
  const DWORD frame = (((64 + Div255(alpha * 191)) << 24)
      | (Div255(GetRValue(ink) * 64 + red * 191) << 16)
      | (Div255(GetGValue(ink) * 64 + green * 191) << 8)
      | Div255(GetBValue(ink) * 64 + blue * 191));
  const double half_width = width / 2.0, half_height = rows / 2.0;
  const double unclamped_radius = std::min(font_size_ * 0.9, 24.0) * scale;
  const double radius = std::min({unclamped_radius, half_width, half_height});
  const double hover_outer_width = std::max(1.0 * scale, 1.0);
  const double hover_inner_width = std::max(1.5 * scale, 1.0);
  const double border = fully_transparent_hover
      ? (hover_outer_width + hover_inner_width)
      : std::max(hovered_ ? hover_outer_width : 0.0, border_depth_ * 4 * scale);
  const int edge_span = static_cast<int>(std::ceil(std::max(radius, border + 0.5)));
  const int side_columns = std::min(width / 2, edge_span);
  const int top_rows = std::min(rows / 2, edge_span);
  const auto row_at = [&](int y) {
    return target + static_cast<size_t>(y) * stride;
  };

  // Reuse cached rounded-rect strips for both multi-line (height-unclamped)
  // and 1-line pill (height-clamped) subtitles so 1-line <-> 2-line transitions
  // avoid recomputing per-pixel SDF sqrt and premultiplied blends on the UI thread.
  const bool height_unclamped =
      radius < half_height && rows >= 2 * edge_span && edge_span > 0;
  const bool has_middle = top_rows < rows - top_rows;
  const UINT dpi = surface_dpi_ > 0 ? surface_dpi_ : SafeWindowDpi(window_);
  const int hover_slot = hovered_ ? 1 : 0;
  BackgroundStripCache& cache = height_unclamped
      ? unclamped_strip_cache_[hover_slot]
      : clamped_strip_cache_[hover_slot];
  const bool cache_hit =
      cache.valid &&
      cache.top_rows == top_rows &&
      cache.width == width &&
      (height_unclamped || cache.rows == rows) &&
      cache.dpi == dpi &&
      cache.font_size == font_size_ &&
      cache.border_depth == border_depth_ &&
      cache.background == background_ &&
      cache.opacity == opacity_ &&
      cache.hovered == hovered_ &&
      cache.top_strip.size() == static_cast<size_t>(top_rows) * width &&
      (!has_middle || cache.middle_row.size() == static_cast<size_t>(width));
  if (cache_hit) {
    for (int y = 0; y < top_rows; ++y) {
      const DWORD* src = cache.top_strip.data() + static_cast<size_t>(y) * width;
      std::copy_n(src, width, row_at(y));
      std::copy_n(src, width, row_at(rows - y - 1));
    }
    if (has_middle) {
      for (int y = top_rows; y < rows - top_rows; ++y) {
        std::copy_n(cache.middle_row.data(), width, row_at(y));
      }
    }
    active_strip_cache_ = &cache;
    background_dirty_ = false;
    return;
  }

  const auto paint_row = [&](int y) {
    auto* row = row_at(y);
    const double qy = std::abs(y + 0.5 - half_height) - (half_height - radius);
    const auto pixel_at = [&](int x) {
      const double qx = std::abs(x + 0.5 - half_width) - (half_width - radius);
      const double out_x = std::max(qx, 0.0);
      const double out_y = std::max(qy, 0.0);
      const double signed_dist = std::sqrt(out_x * out_x + out_y * out_y)
          + std::min(std::max(qx, qy), 0.0) - radius;
      const double edge = -signed_dist;
      const double outer_cov = std::clamp(edge + 0.5, 0.0, 1.0);
      if (fully_transparent_hover) {
        const double ring_cov = std::clamp(edge - hover_outer_width + 0.5, 0.0, 1.0);
        const double inner_cov = std::clamp(edge - border + 0.5, 0.0, 1.0);
        const DWORD stroke = BlendAndScalePremul(hover_outer_ring, hover_inner_ring, ring_cov, 1.0);
        return BlendAndScalePremul(stroke, background, inner_cov, outer_cov);
      }
      const double inner_cov = border > 0.0
          ? std::clamp(edge - border + 0.5, 0.0, 1.0)
          : 1.0;
      const double hover_cov = hovered_
          ? std::clamp(hover_outer_width + 0.5 - edge, 0.0, 1.0)
          : 0.0;
      const DWORD outline = hover_cov > 0.0
          ? BlendAndScalePremul(frame, 0xFFFFFFFFu, 0.2 * hover_cov, 1.0) : frame;
      return BlendAndScalePremul(outline, background, inner_cov, outer_cov);
    };
    // The coverage in the middle of the row is constant. Only the side
    // strips can vary, and the right strip mirrors the left one.
    std::fill(row + side_columns, row + width - side_columns, pixel_at(width / 2));
    for (int x = 0; x < side_columns; ++x) {
      row[x] = row[width - x - 1] = pixel_at(x);
    }
  };
  for (int y = 0; y < top_rows; ++y) {
    paint_row(y);
    std::copy_n(row_at(y), width, row_at(rows - y - 1));
  }
  if (has_middle) {
    paint_row(top_rows);
    for (int y = top_rows + 1; y < rows - top_rows; ++y) {
      std::copy_n(row_at(top_rows), width, row_at(y));
    }
  }
  if (!resizing_) {
    cache.top_strip.resize(static_cast<size_t>(top_rows) * width);
    for (int y = 0; y < top_rows; ++y) {
      std::copy_n(row_at(y), width,
                  cache.top_strip.data() + static_cast<size_t>(y) * width);
    }
    if (has_middle) {
      cache.middle_row.assign(row_at(top_rows), row_at(top_rows) + width);
    } else {
      cache.middle_row.clear();
    }
    cache.width = width;
    cache.rows = height_unclamped ? 0 : rows;
    cache.top_rows = top_rows;
    cache.dpi = dpi;
    cache.font_size = font_size_;
    cache.border_depth = border_depth_;
    cache.background = background_;
    cache.opacity = opacity_;
    cache.hovered = hovered_;
    cache.valid = true;
    active_strip_cache_ = &cache;
  } else {
    active_strip_cache_ = nullptr;
  }
  background_dirty_ = false;
}

void SubtitleWindow::RestoreBackgroundRect(DWORD* target, size_t stride,
                                           int width, int rows,
                                           const RECT& restore) const {
  if (!active_strip_cache_ || restore.right <= restore.left ||
      restore.bottom <= restore.top) {
    return;
  }
  const LONG copy_width = restore.right - restore.left;
  for (LONG y = restore.top; y < restore.bottom; ++y) {
    const DWORD* background_row = active_strip_cache_->Row(y, rows);
    std::copy_n(background_row + restore.left, copy_width,
                target + static_cast<size_t>(y) * stride + restore.left);
  }
}

void SubtitleWindow::Paint(HDC screen) {
  if (!window_) return;
  RECT rect; GetClientRect(window_, &rect);
  const int width = rect.right, rows = rect.bottom;
  const UINT dpi = SafeWindowDpi(window_);
  if (width <= 0 || rows <= 0 || !EnsureFont(dpi)
      || !EnsureSurface(screen, width, rows)) return;
  if (surface_dpi_ != dpi) {
    mask_ready_ = false;
    surface_dpi_ = dpi;
    background_dirty_ = content_dirty_ = true;
  }
  if (!resizing_ && !background_dirty_ && active_strip_cache_ == nullptr) {
    background_dirty_ = true;
  }
  const bool background_changed = background_dirty_;
  const bool was_content_dirty = content_dirty_;
  if (!background_changed && !was_content_dirty && surface_uploaded_) return;
  const RECT previous_text_bounds = painted_text_bounds_;
  const double scale = dpi / 96.0;
  const size_t stride = surface_capacity_width_;
  bool background_painted_directly = false;
  if (resizing_) {
    // During live resize, paint straight into the DIB and populate the strip
    // cache once in WM_EXITSIZEMOVE.
    if (background_changed || was_content_dirty) {
      PaintBackground(pixels_, stride, width, rows, scale);
      background_painted_directly = true;
    }
  } else if (background_changed) {
    // Paint directly into the output DIB from the strip cache (single copy
    // instead of copying into an intermediate full-window background buffer).
    PaintBackground(pixels_, stride, width, rows, scale);
    background_painted_directly = true;
  }
  if (was_content_dirty || background_changed) {
    if (!background_painted_directly) {
      // Only the previous caption's clipped text and shadow can differ from the
      // cached background when the window geometry and appearance are unchanged.
      RestoreBackgroundRect(pixels_, stride, width, rows, painted_text_bounds_);
    }
    painted_text_bounds_ = {};
    RECT text_rect = rect;
    InflateRect(&text_rect, -HorizontalPadding(scale), -VerticalPadding(scale));
    if (!entries_.empty() && !IsRectEmpty(&text_rect)) {
      const int text_w = text_rect.right - text_rect.left;
      const int source_inset = std::min(SourceHorizontalInset(scale), std::max(0, (text_w - 1) / 2));
      const int source_w = std::max(1, text_w - 2 * source_inset);
      const int text_height = MeasureText(output_dc_, text_w, source_w, dpi);
      const int available_height = text_rect.bottom - text_rect.top;
      if (text_height > 0 && available_height > text_height) {
        text_rect.top += (available_height - text_height) / 2;
      }
      if (text_height > 0) {
        text_rect.bottom = std::min<LONG>(text_rect.bottom, text_rect.top + text_height);
      }
      const int text_h = text_rect.bottom - text_rect.top;
      if (text_height > 0 && text_w > 0 && text_h > 0 &&
          EnsureMaskSurface(screen, text_w, text_h)) {
        // The separate grayscale mask is sized to the clipped text box, keeping
        // text opacity independent from the translucent background.
        const size_t mask_stride = mask_capacity_width_;
        // Background, hover and text color updates reuse the last grayscale
        // mask and shadow. Geometry changes invalidate both together.
        const bool reuse_mask = mask_ready_ && !resizing_;
        if (!reuse_mask) {
          for (int y = 0; y < text_h; ++y) {
            std::memset(coverage_ + static_cast<size_t>(y) * mask_stride, 0,
                        static_cast<size_t>(text_w) * sizeof(DWORD));
          }
          auto previous = SelectObject(mask_dc_, font_);
          SetBkMode(mask_dc_, TRANSPARENT);
          TEXTMETRICW main_metrics{};
          const LONG main_line_h = GetTextMetricsW(mask_dc_, &main_metrics)
              ? std::max<LONG>(1, main_metrics.tmHeight + main_metrics.tmExternalLeading)
              : 0;
          RECT local_rect{0, 0, text_w, 0};
          const auto draw = [&](const std::wstring& value, LONG height, HFONT font, UINT flags,
                                LONG inset_x, LONG line_h) {
            if (height <= 0 || local_rect.top >= text_h) return;
            const LONG remaining = text_h - local_rect.top;
            LONG draw_h = std::min<LONG>(height, remaining);
            if (draw_h < height && line_h > 0) {
              // Avoid slicing a partially visible line in half when clamped to screen height.
              draw_h = (draw_h / line_h) * line_h;
              if (draw_h <= 0) {
                local_rect.top = text_h;
                return;
              }
            }
            RECT box{inset_x, local_rect.top, std::max<LONG>(inset_x + 1, text_w - inset_x),
                local_rect.top + draw_h};
            SelectObject(mask_dc_, font);
            SetTextColor(mask_dc_, font == source_font_ ? RGB(191, 191, 191) : RGB(255, 255, 255));
            if (draw_h < height) flags |= DT_END_ELLIPSIS;
            DrawTextW(mask_dc_, value.c_str(), -1, &box, flags);
            local_rect.top = box.bottom;
          };
          for (size_t i = 0; i < entries_.size() && local_rect.top < text_h; ++i) {
            const auto& height = measured_entries_[i];
            local_rect.top += height.gap;
            draw(entries_[i].source, height.source, source_font_, kSourceFlags, source_inset, height.source);
            draw(entries_[i].text, height.text, font_, kTextFlags, 0, main_line_h);
          }
          GdiFlush();
          // DrawText lays out across the window, but only pixels touched by the
          // glyphs and their shadow need compositing. Record per-row spans so
          // blank gap rows skip the CPU shadow blur completely.
          glyph_bounds_ = {text_w, text_h, 0, 0};
          glyph_row_spans_.assign(static_cast<size_t>(text_h), {text_w, 0});
          for (int y = 0; y < text_h; ++y) {
            const DWORD* row = coverage_ + static_cast<size_t>(y) * mask_stride;
            int first = 0;
            // Scan two 32-bit pixels at a time to skip blank margins quickly.
            while (first + 1 < text_w) {
              uint64_t pair;
              std::memcpy(&pair, row + first, sizeof(pair));
              if (pair != 0) break;
              first += 2;
            }
            while (first < text_w && (row[first] & 255u) == 0) ++first;
            if (first >= text_w) continue;
            int last = text_w;
            while (last - 2 >= first) {
              uint64_t pair;
              std::memcpy(&pair, row + last - 2, sizeof(pair));
              if (pair != 0) break;
              last -= 2;
            }
            while (last > first && (row[last - 1] & 255u) == 0) --last;
            glyph_row_spans_[static_cast<size_t>(y)] = {first, last};
            glyph_bounds_.left = std::min<LONG>(glyph_bounds_.left, first);
            glyph_bounds_.right = std::max<LONG>(glyph_bounds_.right, last);
            glyph_bounds_.top = std::min<LONG>(glyph_bounds_.top, y);
            glyph_bounds_.bottom = y + 1;
          }
          SelectObject(mask_dc_, previous);
        }
        const auto& glyph_bounds = glyph_bounds_;
        const DWORD red = GetRValue(text_color_), green = GetGValue(text_color_);
        const DWORD blue = GetBValue(text_color_);
        const int shadow_dy = std::max(1, static_cast<int>(std::lround(2.0 * scale)));
        // Flutter's Shadow(blurRadius: 4) uses sigma = 4 * 0.57735 + 0.5 ~= 2.8094
        // logical px. For a 2-pass box blur per axis, sigma^2 = 2*r*(r + 1)/3,
        // so r = (sqrt(1 + 6 * sigma_phys^2) - 1) / 2 tracks Flutter across DPIs.
        const double target_sigma = (4.0 * 0.57735 + 0.5) * scale;
        const int blur_r = std::max(
            1,
            static_cast<int>(std::lround(
                (std::sqrt(1.0 + 6.0 * target_sigma * target_sigma) - 1.0) / 2.0)));
        const int blur_spread = blur_r * 2;
        if (!IsRectEmpty(&glyph_bounds)) {
          painted_text_bounds_.left = std::max<LONG>(0, text_rect.left + glyph_bounds.left - blur_spread);
          painted_text_bounds_.top = std::max<LONG>(
              0, text_rect.top + glyph_bounds.top + std::min<LONG>(0, shadow_dy - blur_spread));
          painted_text_bounds_.right = std::min<LONG>(width, text_rect.left + glyph_bounds.right + blur_spread);
          painted_text_bounds_.bottom = std::min<LONG>(
              rows, text_rect.top + glyph_bounds.bottom + shadow_dy + blur_spread);
        }
        if (!IsRectEmpty(&painted_text_bounds_)) {
          const LONG bx0 = painted_text_bounds_.left;
          const LONG bx1 = painted_text_bounds_.right;
          const LONG by0 = painted_text_bounds_.top;
          const LONG by1 = painted_text_bounds_.bottom;
          const LONG bw = bx1 - bx0;
          const LONG bh = by1 - by0;
          const int win = blur_r * 2 + 1;
          const LONG sy_min = std::max<LONG>(0, (by0 - text_rect.top) - shadow_dy - blur_spread);
          const LONG sy_max = std::min<LONG>(text_h - 1, (by1 - 1 - text_rect.top) - shadow_dy + blur_spread);
          const LONG h_rows = sy_max >= sy_min ? (sy_max - sy_min + 1) : 0;
          // During live horizontal drag-resize, use a direct offset shadow so
          // the main UI thread skips the 4-pass CPU blur until WM_EXITSIZEMOVE.
          const bool fast_resize_shadow = resizing_ || blur_r <= 0;
          const bool use_blurred_shadow = !fast_resize_shadow && h_rows > 0;
          if (!reuse_mask && use_blurred_shadow) {
            // A box sum is bounded by 255 * win. Reuse exact rounded quotients
            // and pre-scaled shadow alpha LUT for all four passes.
            const size_t sum_count = static_cast<size_t>(255) * win + 1;
            if (box_average_.size() != sum_count) {
              box_average_.resize(sum_count);
              box_average_shadow_.resize(sum_count);
              for (size_t sum = 0; sum < sum_count; ++sum) {
                const uint8_t avg = static_cast<uint8_t>((sum + blur_r) / win);
                box_average_[sum] = avg;
                box_average_shadow_[sum] = static_cast<uint8_t>(Div255(static_cast<DWORD>(avg) * 128u));
              }
            }
            const uint8_t* const avg_lut = box_average_.data();
            const LONG mid_w = bw + blur_r * 2;
            const LONG lx_base = (bx0 - text_rect.left) - blur_r;
            shadow_blur_h1_.resize(static_cast<size_t>(mid_w));
            shadow_blur_a_.resize(static_cast<size_t>(std::max(h_rows, bh)) * bw);
            shadow_row_non_zero_.assign(static_cast<size_t>(h_rows), 0);
            uint8_t* const h1 = shadow_blur_h1_.data();
            for (LONG r = 0; r < h_rows; ++r) {
              const LONG src_y = sy_min + r;
              if (src_y < glyph_bounds.top || src_y >= glyph_bounds.bottom) continue;
              const auto [span_l, span_r] = glyph_row_spans_[static_cast<size_t>(src_y)];
              if (span_l >= span_r) continue;
              shadow_row_non_zero_[static_cast<size_t>(r)] = 1;
              const DWORD* const mask_row =
                  coverage_ + static_cast<size_t>(src_y) * mask_stride;
              const auto sample_mask = [mask_row, text_w](LONG lx) -> uint32_t {
                return (lx >= 0 && lx < text_w) ? (mask_row[lx] & 255u) : 0u;
              };
              uint32_t sum = 0;
              for (int k = -blur_r; k <= blur_r; ++k) {
                sum += sample_mask(lx_base + k);
              }
              // Split H1 into clamped left/right borders and a branchless interior.
              const LONG j_last = mid_w - 1;
              const LONG safe_begin = std::clamp<LONG>(blur_r - lx_base, 0, j_last);
              const LONG safe_end = std::clamp<LONG>(text_w - 1 - blur_r - lx_base, safe_begin, j_last);
              LONG j = 0;
              for (; j < safe_begin; ++j) {
                h1[j] = avg_lut[sum];
                sum += sample_mask(lx_base + j + blur_r + 1)
                    - sample_mask(lx_base + j - blur_r);
              }
              for (; j < safe_end; ++j) {
                h1[j] = avg_lut[sum];
                sum += (mask_row[lx_base + j + blur_r + 1] & 255u)
                    - (mask_row[lx_base + j - blur_r] & 255u);
              }
              for (; j < j_last; ++j) {
                h1[j] = avg_lut[sum];
                sum += sample_mask(lx_base + j + blur_r + 1)
                    - sample_mask(lx_base + j - blur_r);
              }
              h1[j_last] = avg_lut[sum];

              uint8_t* const dst = shadow_blur_a_.data() + static_cast<size_t>(r) * bw;
              sum = 0;
              for (int k = 0; k < win; ++k) {
                sum += h1[k];
              }
              const LONG col_last = bw - 1;
              for (LONG col = 0; col < col_last; ++col) {
                dst[col] = avg_lut[sum];
                sum += static_cast<uint32_t>(h1[col + win]) - static_cast<uint32_t>(h1[col]);
              }
              dst[col_last] = avg_lut[sum];
            }
          }
          const LONG vy0 = (by0 - text_rect.top) - shadow_dy - blur_r;
          const LONG v1_rows = bh + blur_r * 2;
          if (!reuse_mask && use_blurred_shadow) {
            const uint8_t* const avg_lut = box_average_.data();
            shadow_blur_b_.resize(static_cast<size_t>(v1_rows) * bw);
            shadow_col_sums_.assign(static_cast<size_t>(bw), 0);
            uint32_t* const col_sums = shadow_col_sums_.data();
            const auto a_row = [&](LONG sy) -> const uint8_t* {
              if (sy < sy_min || sy > sy_max) return nullptr;
              const size_t idx = static_cast<size_t>(sy - sy_min);
              if (!shadow_row_non_zero_[idx]) return nullptr;
              return shadow_blur_a_.data() + idx * bw;
            };
            for (int k = -blur_r; k <= blur_r; ++k) {
              if (const auto* src = a_row(vy0 + k)) {
                for (LONG col = 0; col < bw; ++col) col_sums[col] += src[col];
              }
            }
            for (LONG i = 0; i < v1_rows; ++i) {
              uint8_t* const dst = shadow_blur_b_.data() + static_cast<size_t>(i) * bw;
              for (LONG col = 0; col < bw; ++col) {
                dst[col] = avg_lut[col_sums[col]];
              }
              if (i + 1 < v1_rows) {
                const LONG sy = vy0 + i;
                const auto* add_row = a_row(sy + blur_r + 1);
                const auto* sub_row = a_row(sy - blur_r);
                if (add_row && sub_row) {
                  for (LONG col = 0; col < bw; ++col) {
                    col_sums[col] += static_cast<uint32_t>(add_row[col]) - static_cast<uint32_t>(sub_row[col]);
                  }
                } else if (add_row) {
                  for (LONG col = 0; col < bw; ++col) col_sums[col] += add_row[col];
                } else if (sub_row) {
                  for (LONG col = 0; col < bw; ++col) col_sums[col] -= sub_row[col];
                }
              }
            }
            std::memset(col_sums, 0, static_cast<size_t>(bw) * sizeof(uint32_t));
            for (int k = 0; k < win; ++k) {
              const auto* src = shadow_blur_b_.data() + static_cast<size_t>(k) * bw;
              for (LONG col = 0; col < bw; ++col) col_sums[col] += src[col];
            }
          }
          const uint8_t* const shadow_lut =
              use_blurred_shadow ? box_average_shadow_.data() : nullptr;
          uint32_t* const col_sums =
              use_blurred_shadow ? shadow_col_sums_.data() : nullptr;
          const LONG local_x0 = bx0 - text_rect.left;
          const auto blend_pixel = [red, green, blue](DWORD destination, DWORD a, DWORD alpha_s) -> DWORD {
            if (alpha_s > 0) {
              const DWORD inv_s = 255 - alpha_s;
              destination =
                  ((alpha_s + Div255((destination >> 24) * inv_s)) << 24)
                  | (Div255(((destination >> 16) & 255) * inv_s) << 16)
                  | (Div255(((destination >> 8) & 255) * inv_s) << 8)
                  | Div255((destination & 255) * inv_s);
            }
            if (a == 0) return destination;
            const DWORD inverse = 255 - a;
            return ((a + Div255((destination >> 24) * inverse)) << 24)
                | (Div255(red * a + ((destination >> 16) & 255) * inverse) << 16)
                | (Div255(green * a + ((destination >> 8) & 255) * inverse) << 8)
                | (Div255(blue * a + (destination & 255) * inverse));
          };
          for (LONG r_out = 0; r_out < bh; ++r_out) {
            const LONG y = by0 + r_out;
            DWORD* const output_row = pixels_ + static_cast<size_t>(y) * stride + bx0;
            const LONG local_y = y - text_rect.top;
            const DWORD* const glyph_row = (local_y >= 0 && local_y < text_h)
                ? (coverage_ + static_cast<size_t>(local_y) * mask_stride)
                : nullptr;
            if (use_blurred_shadow) {
              // The horizontal intermediate is dead after the first vertical
              // pass. Reuse its storage for the final per-pixel shadow alpha.
              uint8_t* const shadow =
                  shadow_blur_a_.data() + static_cast<size_t>(r_out) * bw;
              if (!reuse_mask) {
                for (LONG col = 0; col < bw; ++col) {
                  shadow[col] = shadow_lut[col_sums[col]];
                }
              }
              for (LONG col = 0; col < bw; ++col) {
                const LONG local_x = local_x0 + col;
                const DWORD a = (glyph_row && local_x >= 0 && local_x < text_w)
                    ? (glyph_row[local_x] & 255u)
                    : 0u;
                const DWORD alpha_s = shadow[col];
                if (a == 0 && alpha_s == 0) continue;
                output_row[col] = blend_pixel(output_row[col], a, alpha_s);
              }
              if (!reuse_mask && r_out + 1 < bh) {
                const auto* add_row =
                    shadow_blur_b_.data() + static_cast<size_t>(r_out + win) * bw;
                const auto* sub_row =
                    shadow_blur_b_.data() + static_cast<size_t>(r_out) * bw;
                for (LONG col = 0; col < bw; ++col) {
                  col_sums[col] += static_cast<uint32_t>(add_row[col]) - static_cast<uint32_t>(sub_row[col]);
                }
              }
            } else {
              const LONG shadow_y = local_y - shadow_dy;
              const DWORD* const fast_shadow_row =
                  (fast_resize_shadow && shadow_y >= 0 && shadow_y < text_h)
                      ? (coverage_ + static_cast<size_t>(shadow_y) * mask_stride)
                      : nullptr;
              for (LONG col = 0; col < bw; ++col) {
                const LONG local_x = local_x0 + col;
                const bool in_bounds = local_x >= 0 && local_x < text_w;
                const DWORD a = (glyph_row && in_bounds) ? (glyph_row[local_x] & 255u) : 0u;
                const DWORD alpha_s = (fast_shadow_row && in_bounds)
                    ? Div255((fast_shadow_row[local_x] & 255u) * 128u)
                    : 0u;
                if (a == 0 && alpha_s == 0) continue;
                output_row[col] = blend_pixel(output_row[col], a, alpha_s);
              }
            }
          }
        }
        mask_ready_ = !resizing_;
      }
    }
    content_dirty_ = false;
  }
  RECT bounds; GetWindowRect(window_, &bounds);
  POINT position{bounds.left, bounds.top}, source{}; SIZE size{width, rows};
  BLENDFUNCTION blend{AC_SRC_OVER, 0, static_cast<BYTE>(HasContent() ? 255 : 0), AC_SRC_ALPHA};
  const bool partial = surface_uploaded_ && !background_changed && !resizing_ &&
      uploaded_width_ == width && uploaded_rows_ == rows;
  RECT dirty{};
  if (partial && !UnionRect(&dirty, &previous_text_bounds, &painted_text_bounds_)) return;
  const UPDATELAYEREDWINDOWINFO update{sizeof(update), screen, &position, &size,
      output_dc_, &source, 0, &blend, ULW_ALPHA, partial ? &dirty : nullptr};
  surface_uploaded_ = UpdateLayeredWindowIndirect(window_, &update) != FALSE;
  if (surface_uploaded_) {
    uploaded_width_ = width;
    uploaded_rows_ = rows;
  }
}
LRESULT CALLBACK SubtitleWindow::WndProc(HWND hwnd, UINT message, WPARAM wp, LPARAM lp) {
  auto self = reinterpret_cast<SubtitleWindow*>(GetWindowLongPtr(hwnd, GWLP_USERDATA));
  if (message == WM_NCCREATE) {
    self = static_cast<SubtitleWindow*>(reinterpret_cast<CREATESTRUCT*>(lp)->lpCreateParams);
    SetWindowLongPtr(hwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(self));
  }
  if (!self) return DefWindowProc(hwnd, message, wp, lp);
  if (message == WM_NCHITTEST) {
    if (!self->HasContent()) return HTTRANSPARENT;
    RECT rect; GetWindowRect(hwnd, &rect);
    const int hit_border =
        std::max(4, static_cast<int>(std::lround(8.0 * SafeWindowDpi(hwnd) / 96.0)));
    const int x = static_cast<short>(LOWORD(lp));
    // Vertical height auto-fits subtitle text, so expose horizontal resize only.
    if (x < rect.left + hit_border) return HTLEFT;
    if (x >= rect.right - hit_border) return HTRIGHT;
    return HTCAPTION;
  }
  if (message == WM_SETCURSOR && LOWORD(lp) == HTCAPTION) {
    SetCursor(LoadCursor(nullptr, IDC_SIZEALL));
    return TRUE;
  }
  if ((message == WM_NCMOUSEMOVE && !self->hovered_) ||
      (message == WM_NCMOUSELEAVE && self->hovered_)) {
    self->hovered_ = message == WM_NCMOUSEMOVE;
    if (self->hovered_) {
      TRACKMOUSEEVENT tme{sizeof(tme), TME_LEAVE | TME_NONCLIENT, hwnd, 0};
      TrackMouseEvent(&tme);
    }
    if (IsWindowVisible(hwnd)) {
      self->background_dirty_ = true;
      self->content_dirty_ = true;
      InvalidateRect(hwnd, nullptr, FALSE);
    }
  }
  if (message == WM_GETMINMAXINFO) {
    const double scale = SafeWindowDpi(hwnd) / 96.0;
    reinterpret_cast<MINMAXINFO*>(lp)->ptMinTrackSize = {
        static_cast<LONG>(std::lround(160 * scale)),
        static_cast<LONG>(std::lround(44 * scale))};
    return 0;
  }
  if (message == WM_SIZING && self->in_size_move_) {
    auto* rect = reinterpret_cast<RECT*>(lp);
    if (rect) {
      if (!self->has_anchor_) self->SyncAnchorFromBounds(*rect);
      const LONG proposed_w = rect->right - rect->left;
      const UINT dpi = SafeWindowDpi(hwnd);
      const double scale = dpi / 96.0;
      const int pad_x = self->HorizontalPadding(scale);
      const int pad_y = self->VerticalPadding(scale);
      const int text_w = std::max(1L, proposed_w - 2 * pad_x);
      const int source_w = std::max(1, text_w - 2 * self->SourceHorizontalInset(scale));
      if (self->EnsureFont(dpi)) {
        HDC dc = GetDC(hwnd);
        int text_h = 0;
        if (dc) {
          text_h = self->MeasureText(dc, text_w, source_w, dpi);
          ReleaseDC(hwnd, dc);
        }
        const LONG base_h = self->BaselineHeight(dpi);
        const LONG desired_h = text_h > 0
            ? std::max<LONG>(base_h, text_h + 2 * pad_y)
            : base_h;
        MONITORINFO monitor{sizeof(MONITORINFO)};
        HMONITOR target_monitor = MonitorFromRect(rect, MONITOR_DEFAULTTONEAREST);
        if (!target_monitor) {
          target_monitor = MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
        }
        const bool has_work = target_monitor && GetMonitorInfo(target_monitor, &monitor) &&
            monitor.rcWork.bottom > monitor.rcWork.top;
        const LONG max_h = has_work
            ? std::max<LONG>(1, monitor.rcWork.bottom - monitor.rcWork.top)
            : desired_h;
        const LONG clamped_h = std::min<LONG>(desired_h, max_h);
        if (has_work) {
          const auto& area = monitor.rcWork;
          if (self->bottom_anchored_) {
            const LONG bottom = std::clamp<LONG>(
                rect->bottom, area.top + clamped_h, area.bottom);
            rect->bottom = bottom;
            rect->top = bottom - clamped_h;
          } else {
            const LONG top = std::clamp<LONG>(
                rect->top, area.top, area.bottom - clamped_h);
            rect->top = top;
            rect->bottom = top + clamped_h;
          }
        } else if (self->bottom_anchored_) {
          rect->top = rect->bottom - clamped_h;
        } else {
          rect->bottom = rect->top + clamped_h;
        }
        return TRUE;
      }
    }
  }
  if (message == WM_ENTERSIZEMOVE) {
    self->in_size_move_ = true;
    self->resizing_ = false;
  }
  if (message == WM_EXITSIZEMOVE) {
    const bool was_resizing = self->resizing_;
    self->in_size_move_ = false;
    self->resizing_ = false;
    self->CancelResizePaintTimer();
    RECT final_bounds{};
    if (GetWindowRect(hwnd, &final_bounds)) {
      if (!was_resizing) {
        MONITORINFO monitor{sizeof(MONITORINFO)};
        const HMONITOR target_monitor =
            MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
        if (target_monitor && GetMonitorInfo(target_monitor, &monitor) &&
            monitor.rcWork.right > monitor.rcWork.left &&
            monitor.rcWork.bottom > monitor.rcWork.top) {
          const auto& area = monitor.rcWork;
          const LONG width = final_bounds.right - final_bounds.left;
          const LONG height = final_bounds.bottom - final_bounds.top;
          const LONG max_left = std::max<LONG>(area.left, area.right - width);
          const LONG max_top = std::max<LONG>(area.top, area.bottom - height);
          const LONG clamped_left = std::clamp<LONG>(final_bounds.left, area.left, max_left);
          const LONG clamped_top = std::clamp<LONG>(final_bounds.top, area.top, max_top);
          if (clamped_left != final_bounds.left || clamped_top != final_bounds.top) {
            SetWindowPos(hwnd, nullptr, clamped_left, clamped_top, 0, 0,
                         SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE);
            final_bounds = {clamped_left, clamped_top,
                            clamped_left + width, clamped_top + height};
            self->placement_dirty_ = true;
          }
        }
      }
      self->SyncAnchorFromBounds(final_bounds);
    }
    if (was_resizing) {
      self->has_fitted_cue_ = false;
      self->background_dirty_ = true;
      self->content_dirty_ = true;
      if (IsWindowVisible(hwnd)) {
        self->FitText();
        self->PresentNow();
        if (GetWindowRect(hwnd, &final_bounds)) {
          self->SyncAnchorFromBounds(final_bounds);
        }
      }
    }
    self->SavePlacement();
    if (was_resizing && self->on_width_changed_) {
      self->on_width_changed_(self->CurrentLogicalWidth());
    }
    self->SyncHoverState();
  }
  if (message == WM_DISPLAYCHANGE ||
      (message == WM_SETTINGCHANGE && (wp == SPI_SETWORKAREA || wp == 0))) {
    self->has_fitted_cue_ = false;
    self->background_dirty_ = true;
    self->content_dirty_ = true;
    self->layout_dirty_ = true;
    self->measured_text_width_ = 0;
    self->measured_source_width_ = 0;
    if (IsWindowVisible(hwnd)) {
      self->FitText();
      InvalidateRect(hwnd, nullptr, FALSE);
    }
    return 0;
  }
  if (message == WM_DPICHANGED) {
    self->has_fitted_cue_ = false;
    self->background_dirty_ = true;
    self->content_dirty_ = true;
    self->layout_dirty_ = true;
    self->measured_text_width_ = 0;
    self->measured_source_width_ = 0;
    self->dpi_changing_ = true;
    const auto* suggested = reinterpret_cast<const RECT*>(lp);
    SetWindowPos(hwnd, nullptr, suggested->left, suggested->top,
        suggested->right - suggested->left, suggested->bottom - suggested->top,
        SWP_NOZORDER | SWP_NOACTIVATE);
    self->dpi_changing_ = false;
    RECT dpi_bounds{};
    if (GetWindowRect(hwnd, &dpi_bounds)) {
      self->SyncAnchorFromBounds(dpi_bounds);
    }
    if (IsWindowVisible(hwnd)) {
      self->FitText();
      self->PresentNow();
    }
    return 0;
  }
  if (message == WM_MOVE) {
    if (IsWindowVisible(hwnd) && !self->fitting_text_) {
      self->placement_dirty_ = true;
    }
  }
  if (message == WM_SIZE) {
    if (self->in_size_move_ && !self->dpi_changing_) self->resizing_ = true;
    if (IsWindowVisible(hwnd) && !self->fitting_text_) {
      self->placement_dirty_ = true;
    }
    self->content_dirty_ = true;
    if (IsWindowVisible(hwnd) && !self->dpi_changing_) {
      if (!self->resizing_) self->FitText();
      if (!self->fitting_text_) InvalidateRect(hwnd, nullptr, FALSE);
    }
  }
  if (message == WM_TIMER && wp == kResizePaintTimer) {
    const bool pending = self->resize_paint_pending_;
    self->CancelResizePaintTimer();
    if (pending && IsWindowVisible(hwnd)) InvalidateRect(hwnd, nullptr, FALSE);
    return 0;
  }
  if (message == WM_PAINT) {
    if (IsWindowVisible(hwnd) && self->layout_dirty_ && !self->resizing_ &&
        !(self->resizing_ && self->resize_paint_timer_)) {
      self->FitText();
    }
    PAINTSTRUCT ps;
    HDC screen = BeginPaint(hwnd, &ps);
    if (IsWindowVisible(hwnd)) {
      if (self->resizing_ && self->resize_paint_timer_) {
        self->resize_paint_pending_ = true;
      } else {
        if (self->resizing_) {
          // Draw the first drag frame promptly and merge subsequent invalidations
          // while the current size is still being painted and uploaded.
          self->resize_paint_timer_ =
              SetTimer(hwnd, kResizePaintTimer, kResizePaintIntervalMs, nullptr) != 0;
        }
        self->Paint(screen);
      }
    }
    EndPaint(hwnd, &ps);
    return 0;
  }
  return DefWindowProc(hwnd, message, wp, lp);
}
