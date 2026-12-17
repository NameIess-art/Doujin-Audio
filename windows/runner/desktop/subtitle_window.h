#pragma once
#include <windows.h>
#include <flutter/encodable_value.h>
#include <cstdint>
#include <string>
#include <vector>

class SubtitleWindow {
 public:
  explicit SubtitleWindow(HINSTANCE instance);
  ~SubtitleWindow();
  void Show(bool visible);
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
  void LoadPlacement(LONG& x, LONG& y, LONG& width, LONG& height) const;
  void FitText();
  int MeasureText(HDC dc, int width, int source_width, UINT dpi);
  bool EnsureFont(UINT dpi);
  bool EnsureSurface(HDC screen, int width, int rows);
  bool EnsureMaskSurface(HDC screen, int width, int rows);
  void ReleaseMaskSurface();
  void ReleaseSurface();
  void ClearStripCache();
  void SyncHoverState();
  void SyncHitTesting();
  void PaintBackground(DWORD* target, size_t stride, int width, int rows, double scale);
  void Paint(HDC screen);
  void CancelResizePaintTimer();
  static LRESULT CALLBACK WndProc(HWND, UINT, WPARAM, LPARAM);
  HINSTANCE instance_ = nullptr;
  HWND window_ = nullptr;
  std::vector<Entry> entries_;
  bool has_cues_ = false;
  bool has_fitted_cue_ = false;
  std::wstring family_ = L"Segoe UI";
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
  std::vector<DWORD> background_pixels_;
  std::vector<DWORD> cached_top_strip_;
  std::vector<DWORD> cached_middle_row_;
  std::vector<uint8_t> box_average_;
  std::vector<uint8_t> shadow_blur_h1_;
  std::vector<uint8_t> shadow_blur_a_;
  std::vector<uint8_t> shadow_blur_b_;
  std::vector<uint32_t> shadow_col_sums_;
  int strip_width_ = 0, strip_top_rows_ = 0;
  UINT strip_dpi_ = 0;
  double strip_font_size_ = 0.0, strip_border_depth_ = 0.0;
  COLORREF strip_background_ = 0;
  BYTE strip_opacity_ = 0;
  bool strip_hovered_ = false;
  bool background_dirty_ = true, content_dirty_ = true, fitting_text_ = false;
  bool dpi_changing_ = false, sized_during_dpi_change_ = false, resizing_ = false;
  bool in_size_move_ = false;
  bool hovered_ = false, surface_uploaded_ = false, placement_dirty_ = false;
  bool resize_paint_timer_ = false, resize_paint_pending_ = false;
};
