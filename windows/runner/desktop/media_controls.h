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

class MediaControls {
 public:
  explicit MediaControls(HWND window);
  ~MediaControls();
  void Initialize();
  void Update(const flutter::EncodableMap& payload);
  void Clear();
  std::optional<std::string> HandleMessage(UINT message, WPARAM wparam,
                                           LPARAM lparam, HWND content);
  flutter::EncodableMap HotkeyStatus();
 private:
  void EnsureHotkeysRegistered();
  void UpdateThumbnailButtons();
  HICON CachedButtonIcon(int button, bool playing, bool dark);
  void SetThumbnailCover(const flutter::EncodableValue* cover,
                         const std::string* cover_key);
  void SupplyPreviewBitmap(int width, int height, bool live_preview);
  HWND window_;
  bool initialized_ = false;
  bool hotkeys_registered_ = false;
  std::optional<flutter::EncodableMap> pending_update_;
  Microsoft::WRL::ComPtr<ITaskbarList3> taskbar_;
  bool thumbnail_added_ = false;
  bool thumbnail_playing_ = false;
  std::optional<std::array<bool, 5>> thumbnail_state_;
  bool taskbar_dark_ = false;
  std::vector<DWORD> thumbnail_cover_;
  std::optional<uint64_t> thumbnail_cover_hash_;
  std::string thumbnail_cover_key_;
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
