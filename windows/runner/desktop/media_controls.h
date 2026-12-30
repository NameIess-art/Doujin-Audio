#pragma once
#include <windows.h>
#include <flutter/encodable_value.h>
#include <winrt/Windows.Media.h>
#include <wrl/client.h>
#include <shobjidl.h>
#include <array>
#include <memory>
#include <optional>
#include <string>
#include <vector>

struct AudioOutputDevice {
  std::string id;
  std::string name;
  bool is_headphone = false;
  bool is_default = false;
};

class MediaControls {
 public:
  explicit MediaControls(HWND window);
  ~MediaControls();
  void Initialize();
  static std::string DefaultHeadphoneId();
  static std::vector<AudioOutputDevice> ListAudioOutputs();
  void Update(const flutter::EncodableMap& payload);
  bool IsPlaying() const { return any_playing_; }
  void Clear();
  void UpdateTimeline(int64_t position, int64_t duration, bool playing, int revision);

  void SetThumbnailLabels(const std::array<std::wstring, 4>& labels);
  bool CanToggle() const { return active_; }
  bool CanSkipPrevious() const { return active_ && has_previous_; }
  bool CanSkipNext() const { return active_ && has_next_; }
  std::optional<std::string> HandleMessage(UINT message, WPARAM wparam,
                                           LPARAM lparam);
  flutter::EncodableMap HotkeyStatus();
 private:
  void ApplySession(const flutter::EncodableMap& selected, bool playing);
  void ResetTimeline();
  void UpdateProgress();
  int64_t duration_ms_ = 0;
  int64_t position_ms_ = 0;
  int timeline_revision_ = 0;
  bool timeline_playing_ = false;
  int progress_percent_ = -1;
  std::optional<TBPFLAG> progress_state_;
  std::optional<winrt::event_token> position_token_;
  void EnsureHotkeysRegistered();
  void UpdateThumbnailButtons();
  HICON CachedButtonIcon(int button, bool playing, bool dark);
  void SetThumbnailCover(const flutter::EncodableValue* cover,
                         const std::string* cover_key);
  void SetThumbnailCoverPath(const std::string& path,
                             const std::string* cover_key);
  void ApplyDecodedThumbnailCover(std::vector<DWORD> pixels,
                                  const std::string& cover_key);
  void SupplyThumbnail(int max_width, int max_height);
  void CaptureWindowPreview(bool force = false);
  static LRESULT CALLBACK BeforeWindowMinMax(int code, WPARAM wp, LPARAM lp);
  HWND window_;
  HHOOK window_minmax_hook_ = nullptr;
  HBITMAP window_preview_ = nullptr;
  int window_preview_width_ = 0;
  int window_preview_height_ = 0;
  ULONGLONG window_preview_tick_ = 0;
  bool capturing_window_preview_ = false;
  bool private_playback_ = false;
  bool initialized_ = false;
  bool hotkeys_registered_ = false;
  struct PendingSession {
    flutter::EncodableMap selected;
    bool playing;
  };
  std::optional<PendingSession> pending_session_;
  Microsoft::WRL::ComPtr<ITaskbarList3> taskbar_;
  std::array<std::wstring, 4> thumbnail_labels_;
  bool thumbnail_added_ = false;
  bool any_playing_ = false;
  std::optional<uint32_t> thumbnail_button_mask_;
  bool taskbar_dark_ = false;
  std::vector<DWORD> thumbnail_cover_;
  std::optional<uint64_t> thumbnail_cover_hash_;
  std::string thumbnail_cover_key_;
  std::string pending_cover_key_;
  uint64_t cover_generation_ = 0;
  struct CoverDecodeState;
  std::shared_ptr<CoverDecodeState> cover_decode_state_;
  std::array<HICON, 8> button_icons_{};
  bool active_ = false;
  bool has_next_ = false;
  bool has_previous_ = false;
  bool smtc_enabled_ = false;
  std::optional<bool> smtc_next_enabled_;
  std::optional<bool> smtc_previous_enabled_;
  std::optional<winrt::Windows::Media::MediaPlaybackStatus> smtc_status_;
  bool metadata_ready_ = false;
  std::string title_, subtitle_, art_path_;
  std::array<bool, 4> hotkeys_{};
  struct EndpointState;
  winrt::Windows::Media::SystemMediaTransportControls controls_{nullptr};
  winrt::event_token button_token_{};
  std::shared_ptr<EndpointState> endpoint_state_;
};
