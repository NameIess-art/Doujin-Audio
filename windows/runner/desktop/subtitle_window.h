#pragma once
#include <windows.h>
#include <flutter/encodable_value.h>
#include <cstdint>
#include <functional>
#include <string>
#include <vector>

class SubtitleWindow {
 public:
  explicit SubtitleWindow(HINSTANCE instance);
  ~SubtitleWindow();
  bool Show(bool visible);
  double CurrentLogicalWidth() const;
  void SetWidthChangedCallback(std::function<void(double)> callback) {
    on_width_changed_ = std::move(callback);
  }
  struct Entry {
    std::wstring text;
    std::wstring source;
    bool operator==(const Entry& other) const {
      return text == other.text && source == other.source;
    }
  };
  void Update(std::vector<Entry> entries);
  void Style(const flutter::EncodableMap& style);
  void SavePlacement();
 private:
  bool EnsureWindow();
  int HorizontalPadding(double scale) const;
  int VerticalPadding(double scale) const;
  int SourceHorizontalInset(double scale) const;
  LONG BaselineHeight(UINT dpi) const;
  void LoadPlacement(LONG& x, LONG& y, LONG& width, LONG& height);
  void FitText();
  void SyncAnchorFromBounds(const RECT& bounds);
  void PresentNow();
  int MeasureText(HDC dc, int width, int source_width, UINT dpi);
  bool EnsureFont(UINT dpi);
  bool EnsureSurface(HDC screen, int width, int rows);
  bool EnsureMaskSurface(HDC screen, int width, int rows);
  void ReleaseMaskSurface();
  void ReleaseSurface();
  void ClearStripCache();
  void SyncHoverState();
  bool HasContent() const;
  void SyncHitTesting();
  void PaintBackground(DWORD* target, size_t stride, int width, int rows, double scale);
  void RestoreBackgroundRect(DWORD* target, size_t stride, int width, int rows,
                             const RECT& restore) const;
  void Paint(HDC screen);
  void CancelResizePaintTimer();
  static LRESULT CALLBACK WndProc(HWND, UINT, WPARAM, LPARAM);
  struct BackgroundStripCache {
    std::vector<DWORD> top_strip;
    std::vector<DWORD> middle_row;
    int width = 0;
    int rows = 0;
    int top_rows = 0;
    UINT dpi = 0;
    double font_size = 0.0;
    double border_depth = 0.0;
    COLORREF background = 0;
    BYTE opacity = 0;
    bool hovered = false;
    bool valid = false;

    void Clear() {
      std::vector<DWORD>().swap(top_strip);
      std::vector<DWORD>().swap(middle_row);
      width = 0;
      rows = 0;
      top_rows = 0;
      valid = false;
    }

    const DWORD* Row(int y, int total_rows) const {
      if (y < top_rows) {
        return top_strip.data() + static_cast<size_t>(y) * width;
      }
      if (y >= total_rows - top_rows) {
        return top_strip.data() + static_cast<size_t>(total_rows - y - 1) * width;
      }
      return middle_row.data();
    }
  };
  HINSTANCE instance_ = nullptr;
  HWND window_ = nullptr;
  std::vector<Entry> entries_;
  bool has_cues_ = false;
  bool entries_have_kana_ = false;
  bool has_fitted_cue_ = false;
  std::function<void(double)> on_width_changed_;
  std::wstring family_ = L"Segoe UI";
  std::string language_;
  double font_size_ = 16;
  double border_depth_ = 0.5;
  COLORREF text_color_ = RGB(255,255,255);
  COLORREF background_ = RGB(0,0,0);
  BYTE opacity_ = 51;
  HDC output_dc_ = nullptr, mask_dc_ = nullptr;
  HBITMAP output_bitmap_ = nullptr, mask_bitmap_ = nullptr;
  HGDIOBJ previous_output_bitmap_ = nullptr, previous_mask_bitmap_ = nullptr;
  HFONT font_ = nullptr, source_font_ = nullptr;
  int font_height_ = 0;
  std::wstring font_family_;
  DWORD *pixels_ = nullptr, *coverage_ = nullptr;
  int surface_width_ = 0, surface_rows_ = 0;
  int uploaded_width_ = 0, uploaded_rows_ = 0;
  int surface_capacity_width_ = 0, surface_capacity_rows_ = 0;
  int mask_capacity_width_ = 0, mask_capacity_rows_ = 0;
  UINT surface_dpi_ = 0;
  int measured_text_width_ = 0, measured_source_width_ = 0, measured_text_height_ = 0;
  struct EntryHeight {
    LONG gap;
    LONG source;
    LONG text;
  };
  std::vector<EntryHeight> measured_entries_;
  RECT painted_text_bounds_{}, glyph_bounds_{};
  bool mask_ready_ = false;
  BackgroundStripCache unclamped_strip_cache_[2];
  BackgroundStripCache clamped_strip_cache_[2];
  const BackgroundStripCache* active_strip_cache_ = nullptr;
  std::vector<uint8_t> box_average_;
  std::vector<uint8_t> box_average_shadow_;
  std::vector<std::pair<int, int>> glyph_row_spans_;
  std::vector<uint8_t> shadow_row_non_zero_;
  std::vector<uint8_t> shadow_blur_h1_;
  std::vector<uint8_t> shadow_blur_a_;
  std::vector<uint8_t> shadow_blur_b_;
  std::vector<uint32_t> shadow_col_sums_;
  bool background_dirty_ = true, content_dirty_ = true;
  bool layout_dirty_ = true, fitting_text_ = false;
  bool dpi_changing_ = false, resizing_ = false;
  bool in_size_move_ = false;
  bool hovered_ = false, surface_uploaded_ = false, placement_dirty_ = false;
  bool resize_paint_timer_ = false, resize_paint_pending_ = false;
  bool has_anchor_ = false, bottom_anchored_ = false;
  LONG anchor_edge_y_ = 0;
};
