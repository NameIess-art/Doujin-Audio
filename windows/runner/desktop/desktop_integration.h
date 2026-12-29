#pragma once
#include <windows.h>
#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <array>
#include <memory>
#include <optional>
#include <string>
#include <vector>

class SubtitleWindow;
class MediaControls;
class ScheduledTasks;
class NetworkProxy;

class DesktopIntegration {
 public:
  struct StartupPlacement {
    int initial_show_command = SW_SHOWNORMAL;
    std::optional<WINDOWPLACEMENT> maximized_placement;
  };
  static StartupPlacement RestoreStartupPlacement(HWND window);
  DesktopIntegration(HWND window, flutter::BinaryMessenger* messenger,
                     StartupPlacement startup_placement = {});
  ~DesktopIntegration();
  std::optional<LRESULT> HandleMessage(UINT message, WPARAM wparam, LPARAM lparam);
  void AttachContent(HWND content);
  bool LayoutFloatingContent();
  bool IsFloatingPlayer() const { return floating_player_; }
  void Show();
  void ShowInitial();
  void OnFirstFrame(bool show_initially);
  void Activate(bool show_window);
  static constexpr UINT kActivate = WM_APP + 40;
  static constexpr LRESULT kActivateAccepted = 1;
  static constexpr UINT kExit = WM_APP + 43;

 private:
  using Channel = flutter::MethodChannel<flutter::EncodableValue>;
  void Action(const std::string& action);
  void CompleteDeferredInit();
  void CompleteDeferredMediaInit();
  void AddTray(bool explorer_restarted = false);
  void RemoveTray(bool wait_for_completion = false);
  void ShowTrayMenu();
  void SetTrayTooltip(std::wstring text);
  void SetTrayLabels(const flutter::EncodableMap& args);
  bool close_to_tray_ = true;
  bool muted_ = false;
  bool subtitle_visible_ = false;
  bool private_playback_ = false;
  std::wstring timer_summary_;
  std::array<std::wstring, 5> extra_labels_ = {
      L"Mute", L"Subtitle overlay", L"Mini player", L"Private playback", L"Cancel timer"};
  void ShowSystemMenu(POINT point);
  void SetFullscreen(bool enabled);
  void SetFloatingPlayer(bool enabled);
  void ResizeFloatingPlayer(int height, bool entering,
                            const RECT* dpi_suggested = nullptr,
                            UINT override_dpi = 0);
  void RunWindowCommand(const std::string& command);
  void PublishWindowMaximized();
  void UpdateHitTestBounds();
  void UpdateHitTestMetrics();
  LRESULT CaptionHit(POINT screen) const;
  void SetCaptionButtonState(const char* state);
  void CancelCaptionPress();
  static LRESULT CALLBACK ContentProc(HWND content, UINT message, WPARAM wparam,
      LPARAM lparam, UINT_PTR id, DWORD_PTR data);
  void SavePlacement();
  void RefreshPower();
  void EndSession();
  void UpdateTheme();
  bool UsesDarkTheme() const;
  struct AsyncIoState;
  struct TrayState;
  void OpenContainingFolder(const flutter::EncodableMap& args,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>& result);
  void GetStorageUsage(const flutter::EncodableMap& args,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>& result);
  void OpenReleasePage(const flutter::EncodableMap& args,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>& result);
  void InstallWindowsUpdate(const flutter::EncodableMap& args,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>& result);
  void ReplyAsyncIo();
  std::shared_ptr<AsyncIoState> async_io_;
  std::shared_ptr<TrayState> tray_state_;
  HWND window_;
  HWND content_ = nullptr;
  std::shared_ptr<bool> alive_ = std::make_shared<bool>(true);
  bool ready_ = false;
  bool first_frame_ready_ = false;
  bool deferred_init_done_ = false;
  bool deferred_media_init_done_ = false;
  bool initial_shown_ = false;
  bool hide_when_tray_ready_ = false;
  bool pending_activate_ = false;
  bool pending_activate_show_ = false;
  bool quitting_ = false;
  bool ending_session_ = false;
  bool fullscreen_ = false;
  bool floating_player_ = false;
  bool in_size_move_ = false;
  SIZE size_move_client_size_{0, 0};
  bool window_resizing_ = false;
  bool floating_moving_ = false;
  struct FloatingGeometry {
    int width;
    int collapsed_height;
    int expanded_height;
    int max_height;
    int expanded_radius;
  };
  FloatingGeometry floating_geometry_{};
  int floating_height_ = 0;
  int applied_floating_pixel_width_ = 0;
  int applied_floating_pixel_height_ = 0;
  int applied_floating_rgn_diameter_ = -1;
  RECT client_screen_rect_{};
  int resize_border_x_ = 0;
  int resize_border_y_ = 0;
  int caption_buttons_width_ = 0;
  int caption_height_ = 0;
  int maximize_left_inset_ = 0;
  int maximize_right_inset_ = 0;
  bool caption_visible_ = false;
  bool caption_pressed_ = false;
  std::string caption_button_state_ = "normal";
  int caption_resize_border_y_ = 0;
  bool hit_test_metrics_valid_ = false;
  bool window_zoomed_ = false;
  mutable POINT last_hit_point_{0, 0};
  mutable LRESULT last_hit_result_ = HTNOWHERE;
  mutable bool last_hit_valid_ = false;
  std::optional<bool> window_maximized_;
  bool screen_on_ = false;
  std::string theme_mode_ = "system";
  bool native_menu_open_ = false;
  std::array<std::wstring, 5> tray_labels_ = {
      L"Open", L"Play / pause", L"Previous", L"Next", L"Exit"};
  std::optional<COLORREF> light_window_border_color_;
  std::optional<COLORREF> dark_window_border_color_;
  std::optional<BOOL> applied_dark_mode_;
  std::optional<COLORREF> applied_border_color_;
  EXECUTION_STATE power_flags_ = 0;
  int initial_show_command_ = SW_SHOWNORMAL;
  std::optional<WINDOWPLACEMENT> initial_maximized_placement_;
  WINDOWPLACEMENT placement_{sizeof(WINDOWPLACEMENT)};
  WINDOWPLACEMENT floating_player_restore_{sizeof(WINDOWPLACEMENT)};
  std::vector<std::string> pending_;
  std::unique_ptr<Channel> desktop_;
  std::vector<std::unique_ptr<Channel>> channels_;
  std::unique_ptr<SubtitleWindow> subtitles_;
  std::unique_ptr<MediaControls> media_;
  std::unique_ptr<ScheduledTasks> scheduled_tasks_;
  std::unique_ptr<NetworkProxy> network_proxy_;
};
