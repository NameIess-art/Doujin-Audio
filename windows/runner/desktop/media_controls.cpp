#include "media_controls.h"
#include <SystemMediaTransportControlsInterop.h>
#include <combaseapi.h>
#include <dwmapi.h>
#include <initguid.h>
#include <functiondiscoverykeys_devpkey.h>
#include <mmdeviceapi.h>
#include <propsys.h>
#include <roapi.h>
#include <shlwapi.h>
#include <wincodec.h>
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Storage.Streams.h>
#include <wrl/implements.h>
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cwchar>
#include <functional>
#include <iostream>
#include <mutex>
#include <stdexcept>
#include <string_view>
#include <utility>

using namespace winrt::Windows::Media;
namespace {
constexpr int kControlId = 0x4100;
constexpr UINT kMediaSeek = WM_APP + 54;
constexpr UINT kMediaAction = WM_APP + 41;
constexpr UINT kAudioEndpointChanged = WM_APP + 44;
constexpr UINT kTaskbarCoverReady = WM_APP + 53;
const UINT kTaskbarButtonCreated = RegisterWindowMessageW(L"TaskbarButtonCreated");
constexpr UINT kHotkeyKeys[] = {VK_SPACE, VK_LEFT, VK_RIGHT, VK_UP};
constexpr const char* kHotkeyActions[] = {"toggle", "previous", "next", "showWindow"};

// The taskbar thumbnail uses a fixed-size opaque 4:3 BGRA surface.
constexpr int kCoverWidth = 320;
constexpr int kCoverHeight = 240;
constexpr wchar_t kPreviewOwner[] = L"DoujinAudio.WindowPreviewOwner";

bool DecodeTaskbarCoverWic(const std::wstring& path,
                           std::vector<DWORD>& out_pixels) {
  if (path.empty()) return false;
  using Microsoft::WRL::ComPtr;
  ComPtr<IWICImagingFactory> factory;
  HRESULT hr = CoCreateInstance(
      CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER,
      IID_PPV_ARGS(&factory));
  if (FAILED(hr)) return false;

  ComPtr<IWICBitmapDecoder> decoder;
  hr = factory->CreateDecoderFromFilename(
      path.c_str(), nullptr, GENERIC_READ,
      WICDecodeMetadataCacheOnDemand, &decoder);
  if (FAILED(hr)) return false;

  ComPtr<IWICBitmapFrameDecode> frame;
  hr = decoder->GetFrame(0, &frame);
  if (FAILED(hr)) return false;

  WICBitmapTransformOptions transform = WICBitmapTransformRotate0;
  ComPtr<IWICMetadataQueryReader> metadata_reader;
  if (SUCCEEDED(frame->GetMetadataQueryReader(&metadata_reader))) {
    PROPVARIANT prop;
    PropVariantInit(&prop);
    const wchar_t* const kOrientationQueries[] = {
        L"/app1/ifd/{ushort=274}",
        L"/ifd/{ushort=274}",
    };
    for (const wchar_t* query : kOrientationQueries) {
      if (SUCCEEDED(metadata_reader->GetMetadataByName(query, &prop))) {
        if (prop.vt == VT_UI2) {
          switch (prop.uiVal) {
            case 2: transform = WICBitmapTransformFlipHorizontal; break;
            case 3: transform = WICBitmapTransformRotate180; break;
            case 4: transform = WICBitmapTransformFlipVertical; break;
            case 5:
              transform = static_cast<WICBitmapTransformOptions>(
                  WICBitmapTransformRotate90 | WICBitmapTransformFlipHorizontal);
              break;
            case 6: transform = WICBitmapTransformRotate90; break;
            case 7:
              transform = static_cast<WICBitmapTransformOptions>(
                  WICBitmapTransformRotate270 | WICBitmapTransformFlipHorizontal);
              break;
            case 8: transform = WICBitmapTransformRotate270; break;
            default: break;
          }
        }
        PropVariantClear(&prop);
        break;
      }
      PropVariantClear(&prop);
    }
  }

  ComPtr<IWICBitmapSource> pipeline = frame;
  if (transform != WICBitmapTransformRotate0) {
    ComPtr<IWICBitmapFlipRotator> rotator;
    hr = factory->CreateBitmapFlipRotator(&rotator);
    if (SUCCEEDED(hr) && SUCCEEDED(rotator->Initialize(pipeline.Get(), transform))) {
      pipeline = rotator;
    }
  }

  UINT width = 0, height = 0;
  hr = pipeline->GetSize(&width, &height);
  if (FAILED(hr) || width == 0 || height == 0) return false;

  const double src_w = static_cast<double>(width);
  const double src_h = static_cast<double>(height);
  const double target_aspect = static_cast<double>(kCoverWidth) / kCoverHeight;
  UINT crop_w = width;
  UINT crop_h = height;
  if (src_w / src_h > target_aspect) {
    crop_w = (std::max)(1u, static_cast<UINT>(std::lround(src_h * target_aspect)));
  } else {
    crop_h = (std::max)(1u, static_cast<UINT>(std::lround(src_w / target_aspect)));
  }
  crop_w = (std::min)(crop_w, width);
  crop_h = (std::min)(crop_h, height);
  if (crop_w != width || crop_h != height) {
    ComPtr<IWICBitmapClipper> clipper;
    hr = factory->CreateBitmapClipper(&clipper);
    if (FAILED(hr)) return false;
    const WICRect clip_rect{
        static_cast<INT>((width - crop_w) / 2),
        static_cast<INT>((height - crop_h) / 2),
        static_cast<INT>(crop_w),
        static_cast<INT>(crop_h),
    };
    hr = clipper->Initialize(pipeline.Get(), &clip_rect);
    if (FAILED(hr)) return false;
    pipeline = clipper;
  }

  if (crop_w != static_cast<UINT>(kCoverWidth) ||
      crop_h != static_cast<UINT>(kCoverHeight)) {
    ComPtr<IWICBitmapScaler> scaler;
    hr = factory->CreateBitmapScaler(&scaler);
    if (FAILED(hr)) return false;
    hr = scaler->Initialize(
        pipeline.Get(), kCoverWidth, kCoverHeight,
        WICBitmapInterpolationModeFant);
    if (FAILED(hr)) return false;
    pipeline = scaler;
  }

  // Premultiplied BGRA over black is identical to forcing alpha = 0xFF.
  ComPtr<IWICFormatConverter> converter;
  hr = factory->CreateFormatConverter(&converter);
  if (FAILED(hr)) return false;
  hr = converter->Initialize(
      pipeline.Get(), GUID_WICPixelFormat32bppPBGRA,
      WICBitmapDitherTypeNone, nullptr, 0.0, WICBitmapPaletteTypeCustom);
  if (FAILED(hr)) return false;

  out_pixels.resize(static_cast<size_t>(kCoverWidth) * kCoverHeight);
  constexpr UINT kStride = static_cast<UINT>(kCoverWidth) * 4u;
  constexpr UINT kBufferBytes = kStride * static_cast<UINT>(kCoverHeight);
  hr = converter->CopyPixels(
      nullptr, kStride, kBufferBytes,
      reinterpret_cast<BYTE*>(out_pixels.data()));
  if (FAILED(hr)) {
    out_pixels.clear();
    return false;
  }
  auto* words = reinterpret_cast<uint64_t*>(out_pixels.data());
  const size_t word_count = out_pixels.size() / 2;
  constexpr uint64_t kAlphaMask64 = 0xff000000ff000000ULL;
  for (size_t i = 0; i < word_count; ++i) {
    words[i] |= kAlphaMask64;
  }
  if (out_pixels.size() & 1) {
    out_pixels.back() |= 0xff000000u;
  }
  return true;
}

uint64_t HashBytes(const uint8_t* data, size_t size) {
  uint64_t hash = 14695981039346656037ULL;
  for (size_t i = 0; i < size; ++i) {
    hash ^= static_cast<uint64_t>(data[i]);
    hash *= 1099511628211ULL;
  }
  return hash;
}

BITMAPINFO ThumbnailBitmapInfo(int width, int height) {
  BITMAPINFO info{};
  info.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
  info.bmiHeader.biWidth = width;
  info.bmiHeader.biHeight = -height;
  info.bmiHeader.biPlanes = 1;
  info.bmiHeader.biBitCount = 32;
  info.bmiHeader.biCompression = BI_RGB;
  return info;
}

template <typename Paint>
HBITMAP RenderPreviewBitmap(int width, int height, bool reject_blank, Paint paint) {
  if (width <= 0 || height <= 0) return nullptr;
  const auto dc = CreateCompatibleDC(nullptr);
  if (!dc) return nullptr;
  const auto info = ThumbnailBitmapInfo(width, height);
  void* pixels = nullptr;
  const auto bitmap = CreateDIBSection(dc, &info, DIB_RGB_COLORS, &pixels,
                                       nullptr, 0);
  bool painted = false;
  if (bitmap) {
    const auto previous = SelectObject(dc, bitmap);
    if (previous && previous != HGDI_ERROR) {
      painted = paint(dc);
      SelectObject(dc, previous);
      GdiFlush();
    }
  }
  DeleteDC(dc);
  if (painted) {
    auto colors = static_cast<DWORD*>(pixels);
    const size_t pixel_count = static_cast<size_t>(width) * height;
    auto* words = static_cast<uint64_t*>(pixels);
    const size_t word_count = pixel_count / 2;
    constexpr uint64_t kRgbMask64 = 0x00ffffff00ffffffULL;
    constexpr uint64_t kAlphaMask64 = 0xff000000ff000000ULL;
    uint64_t color_accum = 0;
    // DWM uses the alpha channel, which GDI capture and scaling may clear.
    // Use branchless 64-bit word ops so MSVC vectorizes the scan across pairs of pixels.
    if (reject_blank) {
      for (size_t i = 0; i < word_count; ++i) {
        const uint64_t pair = words[i];
        color_accum |= (pair & kRgbMask64);
        words[i] = pair | kAlphaMask64;
      }
      if (pixel_count & 1) {
        const DWORD last = colors[pixel_count - 1];
        color_accum |= (last & 0x00ffffffu);
        colors[pixel_count - 1] = last | 0xff000000u;
      }
    } else {
      for (size_t i = 0; i < word_count; ++i) {
        words[i] |= kAlphaMask64;
      }
      if (pixel_count & 1) {
        colors[pixel_count - 1] |= 0xff000000u;
      }
    }
    if (!reject_blank || color_accum != 0) {
      return bitmap;
    }
  }
  if (bitmap) DeleteObject(bitmap);
  return nullptr;
}

bool TaskbarUsesDarkTheme() {
  DWORD light = 1;
  DWORD size = sizeof(light);
  return RegGetValueW(
             HKEY_CURRENT_USER,
             L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize",
             L"SystemUsesLightTheme", RRF_RT_REG_DWORD, nullptr, &light,
             &size) == ERROR_SUCCESS &&
         light == 0;
}

HICON ButtonIcon(int button, bool playing, bool dark) {
  // A 32-bit alpha icon remains transparent on both light and dark taskbars.
  constexpr int size = 32;
  std::array<DWORD, size * size> pixels{};
  for (int y = 7; y < 25; ++y) {
    for (int x = 5; x < 27; ++x) {
      bool filled;
      if (button == 1 && playing) {
        filled = (x >= 9 && x < 14) || (x >= 18 && x < 23);
      } else {
        const int oriented = button == 0 ? 31 - x : x;
        filled = oriented >= 9 && oriented <= 23 - abs(y - 16) * 3 / 2;
        if (button != 1) filled = filled || (oriented >= 24 && oriented < 27);
      }
      if (filled) pixels[y * size + x] = dark ? 0xffffffff : 0xff000000;
    }
  }
  const auto color = CreateBitmap(size, size, 1, 32, pixels.data());
  std::array<BYTE, size * size / 8> mask_bits{};
  const auto mask = CreateBitmap(size, size, 1, 1, mask_bits.data());
  ICONINFO info{TRUE, 0, 0, mask, color};
  const auto icon = color && mask ? CreateIconIndirect(&info) : nullptr;
  if (color) DeleteObject(color);
  if (mask) DeleteObject(mask);
  return icon;
}

std::optional<std::wstring> LocalPathToFileUri(const std::string& utf8_path) {
  std::wstring path(winrt::to_hstring(utf8_path));
  if (path.empty()) return std::nullopt;
  // UrlCreateFromPathW does not strip extended-length prefixes (\\?\ or \\?\UNC\).
  if (path.size() >= 8 && _wcsnicmp(path.c_str(), L"\\\\?\\UNC\\", 8) == 0) {
    path = L"\\\\" + path.substr(8);
  } else if (path.size() >= 4 && path.compare(0, 4, L"\\\\?\\") == 0) {
    path = path.substr(4);
  }
  DWORD length = std::max<DWORD>(2084, static_cast<DWORD>(path.size() * 3 + 32));
  std::wstring uri(length, L'\0');
  HRESULT hr = UrlCreateFromPathW(path.c_str(), uri.data(), &length, 0);
  if (hr == E_POINTER && length > 0) {
    uri.resize(length);
    hr = UrlCreateFromPathW(path.c_str(), uri.data(), &length, 0);
  }
  if (FAILED(hr) || length == 0) return std::nullopt;
  uri.resize(length);
  return uri;
}
bool IsHeadphone(IPropertyStore* properties) {
  PROPVARIANT form{};
  winrt::check_hresult(properties->GetValue(PKEY_AudioEndpoint_FormFactor, &form));
  const bool headphones = form.vt == VT_UI4 &&
      (form.ulVal == Headphones || form.ulVal == Headset);
  PropVariantClear(&form);
  return headphones;
}

std::string RenderId(IMMDevice* device) {
  LPWSTR raw = nullptr;
  winrt::check_hresult(device->GetId(&raw));
  const std::unique_ptr<wchar_t, decltype(&CoTaskMemFree)> id(raw, CoTaskMemFree);
  // libmpv's WASAPI backend strips the render endpoint prefix from its IDs.
  std::wstring value(id.get());
  constexpr wchar_t prefix[] = L"{0.0.0.00000000}.";
  if (value.rfind(prefix, 0) == 0) value.erase(0, std::size(prefix) - 1);
  return winrt::to_string(value);
}

}  // namespace

std::string MediaControls::DefaultHeadphoneId() {
  Microsoft::WRL::ComPtr<IMMDeviceEnumerator> endpoints;
  winrt::check_hresult(CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr,
      CLSCTX_ALL, IID_PPV_ARGS(&endpoints)));
  Microsoft::WRL::ComPtr<IMMDevice> device;
  if (FAILED(endpoints->GetDefaultAudioEndpoint(eRender, eMultimedia, &device))) return {};
  Microsoft::WRL::ComPtr<IPropertyStore> properties;
  winrt::check_hresult(device->OpenPropertyStore(STGM_READ, &properties));
  return IsHeadphone(properties.Get()) ? RenderId(device.Get()) : std::string{};
}

std::vector<AudioOutputDevice> MediaControls::ListAudioOutputs() {
  using Microsoft::WRL::ComPtr;
  ComPtr<IMMDeviceEnumerator> endpoints;
  winrt::check_hresult(CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr,
      CLSCTX_ALL, IID_PPV_ARGS(&endpoints)));
  ComPtr<IMMDeviceCollection> collection;
  winrt::check_hresult(endpoints->EnumAudioEndpoints(eRender, DEVICE_STATE_ACTIVE, &collection));
  ComPtr<IMMDevice> default_device;
  std::string default_id;
  if (SUCCEEDED(endpoints->GetDefaultAudioEndpoint(eRender, eMultimedia, &default_device))) {
    default_id = RenderId(default_device.Get());
  }
  UINT count = 0;
  winrt::check_hresult(collection->GetCount(&count));
  std::vector<AudioOutputDevice> outputs;
  outputs.reserve(count);
  for (UINT i = 0; i < count; ++i) {
    ComPtr<IMMDevice> device;
    ComPtr<IPropertyStore> properties;
    // A partial snapshot could make an active pinned endpoint look disconnected.
    winrt::check_hresult(collection->Item(i, &device));
    winrt::check_hresult(device->OpenPropertyStore(STGM_READ, &properties));
    AudioOutputDevice output;
    output.id = RenderId(device.Get());
    output.is_default = output.id == default_id;
    output.is_headphone = IsHeadphone(properties.Get());
    PROPVARIANT name{};
    if (SUCCEEDED(properties->GetValue(PKEY_Device_FriendlyName, &name)) &&
        name.vt == VT_LPWSTR && name.pwszVal) {
      output.name = winrt::to_string(name.pwszVal);
    }
    PropVariantClear(&name);
    if (output.name.empty()) output.name = output.id;
    outputs.push_back(std::move(output));
  }
  std::stable_partition(outputs.begin(), outputs.end(),
                        [](const auto& output) { return output.is_default; });
  return outputs;
}

class EndpointNotifications : public Microsoft::WRL::RuntimeClass<
    Microsoft::WRL::RuntimeClassFlags<Microsoft::WRL::ClassicCom>, IMMNotificationClient> {
 public:
  EndpointNotifications(HWND window, const std::wstring& initial) : window_(window), current_(initial) {}
  void InvalidateWindow() {
    std::lock_guard<std::mutex> lock(mutex_);
    window_ = nullptr;
  }
  void PostIfPending() {
    bool notify_disconnected = false;
    HWND window = nullptr;
    std::function<void()> callback;
    {
      std::lock_guard<std::mutex> lock(mutex_);
      if (!window_) return;
      window = window_;
      notify_disconnected = disconnected_;
      if (!notify_disconnected && !previous_defaults_.empty()) {
        callback = on_default_changed_;
      }
    }
    if (notify_disconnected) {
      PostMessage(window, kAudioEndpointChanged, 0, 0);
    } else if (callback) {
      callback();
    }
  }
  void SetDefaultChangedCallback(std::function<void()> callback) {
    std::lock_guard<std::mutex> lock(mutex_);
    on_default_changed_ = std::move(callback);
  }
  HRESULT STDMETHODCALLTYPE OnDeviceStateChanged(LPCWSTR id,DWORD state) override {
    std::lock_guard<std::mutex> lock(mutex_);
    if (!id) return S_OK;
    const ULONGLONG now = GetTickCount64();
    PruneRecentDefaultsLocked(now);
    const bool disconnected = state != DEVICE_STATE_ACTIVE &&
        (current_ == id || EraseRecentDefaultLocked(id));
    if (disconnected) {
      if (current_ == id) current_.clear();
      disconnected_ = true;
    }
    if (window_) PostMessage(window_, kAudioEndpointChanged, disconnected ? 0 : 1, 0);
    return S_OK;
  }
  HRESULT STDMETHODCALLTYPE OnDeviceRemoved(LPCWSTR id) override { return OnDeviceStateChanged(id,DEVICE_STATE_NOTPRESENT); }
  HRESULT STDMETHODCALLTYPE OnDeviceAdded(LPCWSTR id) override {
    return OnDeviceStateChanged(id, DEVICE_STATE_ACTIVE);
  }
  HRESULT STDMETHODCALLTYPE OnPropertyValueChanged(LPCWSTR,const PROPERTYKEY) override { return S_OK; }
  HRESULT STDMETHODCALLTYPE OnDefaultDeviceChanged(EDataFlow flow,ERole role,LPCWSTR id) override {
    if (flow == eRender && role == eMultimedia) {
      std::function<void()> probe_callback;
      {
        std::lock_guard<std::mutex> lock(mutex_);
        const ULONGLONG now = GetTickCount64();
        PruneRecentDefaultsLocked(now);
        const std::wstring next = id ? id : L"";
        if (window_ && current_ != next) PostMessage(window_, kAudioEndpointChanged, 1, 0);
        if (!next.empty()) EraseRecentDefaultLocked(next);
        if (!current_.empty() && current_ != next) {
          // Probe the old device off the UI thread and remember it briefly in
          // case its state transition arrives before the probe finishes.
          const uint64_t generation = ++generation_;
          RecordRecentDefaultLocked(current_, generation, now);
          previous_defaults_.push_back(PendingDefault{std::move(current_), generation});
          probe_callback = on_default_changed_;
        }
        current_ = next;
      }
      if (probe_callback) probe_callback();
    }
    return S_OK;
  }

  // Runs CoreAudio GetDevice/GetState RPCs on a background threadpool worker
  // and posts kAudioEndpointChanged to the UI thread only if disconnected.
  void ProbePreviousDefaults(IMMDeviceEnumerator* enumerator) {
    std::vector<PendingDefault> previous_defaults;
    {
      std::lock_guard<std::mutex> lock(mutex_);
      previous_defaults.swap(previous_defaults_);
    }
    if (previous_defaults.empty() || !enumerator) return;
    std::vector<PendingDefault> confirmed_disconnected;
    std::vector<PendingDefault> confirmed_active;
    for (const auto& entry : previous_defaults) {
      Microsoft::WRL::ComPtr<IMMDevice> device;
      const auto result = enumerator->GetDevice(entry.id.c_str(), &device);
      if (result == HRESULT_FROM_WIN32(ERROR_NOT_FOUND)) {
        confirmed_disconnected.push_back(entry);
        continue;
      }
      DWORD state = 0;
      if (SUCCEEDED(result) && SUCCEEDED(device->GetState(&state))) {
        if (state != DEVICE_STATE_ACTIVE) {
          confirmed_disconnected.push_back(entry);
        } else {
          confirmed_active.push_back(entry);
        }
      }
    }
    if (confirmed_disconnected.empty() && confirmed_active.empty()) return;
    HWND target = nullptr;
    {
      std::lock_guard<std::mutex> lock(mutex_);
      // A previous default that is still active after the switch was a manual
      // output change, not an unplug; clear its pending window so unplugging it
      // later does not falsely pause playback on the new default device.
      for (const auto& entry : confirmed_active) {
        EraseRecentDefaultByGenerationLocked(entry.id, entry.generation);
      }
      bool should_notify = false;
      for (const auto& entry : confirmed_disconnected) {
        if (EraseRecentDefaultByGenerationLocked(entry.id, entry.generation)) {
          should_notify = true;
        }
      }
      if (should_notify) {
        disconnected_ = true;
        target = window_;
      }
    }
    if (target) PostMessage(target, kAudioEndpointChanged, 0, 0);
  }

  bool ConsumeDisconnect() {
    std::lock_guard<std::mutex> lock(mutex_);
    return std::exchange(disconnected_, false);
  }

 private:
  static constexpr ULONGLONG kRecentDefaultWindowMs = 5000;
  static constexpr size_t kMaxRecentDefaults = 8;

  struct PendingDefault {
    std::wstring id;
    uint64_t generation;
  };

  struct RecentDefault {
    std::wstring id;
    uint64_t generation;
    ULONGLONG expires_at_ms;
  };

  void PruneRecentDefaultsLocked(ULONGLONG now) {
    recent_defaults_.erase(
        std::remove_if(recent_defaults_.begin(), recent_defaults_.end(),
                       [now](const RecentDefault& entry) {
                         return now >= entry.expires_at_ms;
                       }),
        recent_defaults_.end());
  }

  bool EraseRecentDefaultLocked(const std::wstring& id) {
    const auto it = std::find_if(
        recent_defaults_.begin(), recent_defaults_.end(),
        [&id](const RecentDefault& entry) { return entry.id == id; });
    if (it == recent_defaults_.end()) return false;
    recent_defaults_.erase(it);
    return true;
  }

  bool EraseRecentDefaultByGenerationLocked(const std::wstring& id,
                                            uint64_t generation) {
    const auto it = std::find_if(
        recent_defaults_.begin(), recent_defaults_.end(),
        [&id, generation](const RecentDefault& entry) {
          return entry.id == id && entry.generation == generation;
        });
    if (it == recent_defaults_.end()) return false;
    recent_defaults_.erase(it);
    return true;
  }

  void RecordRecentDefaultLocked(const std::wstring& id, uint64_t generation,
                                 ULONGLONG now) {
    const ULONGLONG expires_at = now + kRecentDefaultWindowMs;
    for (auto& entry : recent_defaults_) {
      if (entry.id == id) {
        entry.generation = generation;
        entry.expires_at_ms = expires_at;
        return;
      }
    }
    if (recent_defaults_.size() >= kMaxRecentDefaults) {
      recent_defaults_.erase(recent_defaults_.begin());
    }
    recent_defaults_.push_back(RecentDefault{id, generation, expires_at});
  }

  HWND window_;
  std::wstring current_;
  std::mutex mutex_;
  uint64_t generation_ = 0;
  std::vector<PendingDefault> previous_defaults_;
  std::vector<RecentDefault> recent_defaults_;
  std::function<void()> on_default_changed_;
  bool disconnected_ = false;
};

struct MediaControls::EndpointState
    : public std::enable_shared_from_this<MediaControls::EndpointState> {
  std::mutex mutex;
  HWND window = nullptr;
  bool shutting_down = false;
  CO_MTA_USAGE_COOKIE mta_cookie = nullptr;
  Microsoft::WRL::ComPtr<IAgileReference> agile_endpoints;
  Microsoft::WRL::ComPtr<EndpointNotifications> listener;

  ~EndpointState() {
    // Release COM interfaces before releasing our hold on the process MTA.
    agile_endpoints.Reset();
    listener.Reset();
    if (mta_cookie) {
      CoDecrementMTAUsage(mta_cookie);
      mta_cookie = nullptr;
    }
  }

  static void CALLBACK ProbeWorker(PTP_CALLBACK_INSTANCE instance, void* context) {
    CallbackMayRunLong(instance);
    const std::unique_ptr<std::shared_ptr<EndpointState>> owner(
        static_cast<std::shared_ptr<EndpointState>*>(context));
    const auto& state = *owner;
    Microsoft::WRL::ComPtr<IAgileReference> agile;
    Microsoft::WRL::ComPtr<EndpointNotifications> local_listener;
    {
      std::lock_guard<std::mutex> lock(state->mutex);
      if (state->shutting_down) return;
      agile = state->agile_endpoints;
      local_listener = state->listener;
    }
    if (!agile || !local_listener) return;
    const HRESULT com_hr = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    const bool should_uninit = SUCCEEDED(com_hr);
    Microsoft::WRL::ComPtr<IMMDeviceEnumerator> endpoints;
    if (SUCCEEDED(agile->Resolve(IID_PPV_ARGS(&endpoints))) && endpoints) {
      local_listener->ProbePreviousDefaults(endpoints.Get());
    }
    endpoints.Reset();
    agile.Reset();
    local_listener.Reset();
    if (should_uninit) CoUninitialize();
  }

  void ScheduleDefaultProbe() {
    auto self = shared_from_this();
    auto owner = std::make_unique<std::shared_ptr<EndpointState>>(std::move(self));
    if (TrySubmitThreadpoolCallback(ProbeWorker, owner.get(), nullptr)) {
      owner.release();
    }
  }

  static void CALLBACK InitWorker(PTP_CALLBACK_INSTANCE instance, void* context) {
    CallbackMayRunLong(instance);
    const std::unique_ptr<std::shared_ptr<EndpointState>> owner(
        static_cast<std::shared_ptr<EndpointState>*>(context));
    (*owner)->InitializeInBackground(/*allow_changed_mode=*/false);
  }

  void InitializeInBackground(bool allow_changed_mode) {
    HWND target = nullptr;
    {
      std::lock_guard<std::mutex> lock(mutex);
      if (shutting_down) return;
      target = window;
    }
    // On a threadpool thread, RPC_E_CHANGED_MODE indicates an STA with no
    // message loop; avoid creating MMDeviceEnumerator there. Only the UI-thread
    // synchronous fallback may reuse its existing pumped STA.
    const HRESULT com_hr = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    if (FAILED(com_hr) && !(allow_changed_mode && com_hr == RPC_E_CHANGED_MODE)) {
      return;
    }
    const bool should_uninit = SUCCEEDED(com_hr);

    CO_MTA_USAGE_COOKIE cookie = nullptr;
    Microsoft::WRL::ComPtr<IMMDeviceEnumerator> endpoints;
    Microsoft::WRL::ComPtr<IAgileReference> agile;
    Microsoft::WRL::ComPtr<EndpointNotifications> listener_local;

    try {
      winrt::check_hresult(CoIncrementMTAUsage(&cookie));
      winrt::check_hresult(CoCreateInstance(
          __uuidof(MMDeviceEnumerator), nullptr, CLSCTX_ALL,
          IID_PPV_ARGS(&endpoints)));
      winrt::check_hresult(RoGetAgileReference(
          AGILEREFERENCE_DEFAULT, __uuidof(IMMDeviceEnumerator),
          endpoints.Get(), &agile));
      Microsoft::WRL::ComPtr<IMMDevice> device;
      std::wstring id;
      if (SUCCEEDED(endpoints->GetDefaultAudioEndpoint(eRender, eMultimedia, &device))) {
        LPWSTR text = nullptr;
        if (SUCCEEDED(device->GetId(&text))) {
          id = text;
          CoTaskMemFree(text);
        }
      }
      listener_local = Microsoft::WRL::Make<EndpointNotifications>(target, id);
      if (!listener_local) winrt::throw_hresult(E_OUTOFMEMORY);
      std::weak_ptr<EndpointState> weak_self = shared_from_this();
      listener_local->SetDefaultChangedCallback([weak_self]() {
        if (auto locked = weak_self.lock()) {
          locked->ScheduleDefaultProbe();
        }
      });
      winrt::check_hresult(
          endpoints->RegisterEndpointNotificationCallback(listener_local.Get()));
    } catch (const winrt::hresult_error& e) {
      agile.Reset();
      endpoints.Reset();
      listener_local.Reset();
      if (cookie) CoDecrementMTAUsage(cookie);
      const auto message =
          "DoujinAudio: audio endpoint notifications unavailable: " +
          winrt::to_string(e.message()) + "\n";
      OutputDebugStringA(message.c_str());
      std::cerr << message;
      if (should_uninit) CoUninitialize();
      return;
    }

    bool cancel_registration = false;
    {
      std::lock_guard<std::mutex> lock(mutex);
      if (shutting_down) {
        cancel_registration = true;
      } else {
        mta_cookie = cookie;
        agile_endpoints = std::move(agile);
        listener = listener_local;
      }
    }

    if (cancel_registration) {
      listener_local->InvalidateWindow();
      endpoints->UnregisterEndpointNotificationCallback(listener_local.Get());
      agile.Reset();
      endpoints.Reset();
      listener_local.Reset();
      if (cookie) CoDecrementMTAUsage(cookie);
    } else {
      // Re-post if a disconnect fired between callback registration and publish.
      listener_local->PostIfPending();
      listener_local.Reset();
      endpoints.Reset();
    }
    if (should_uninit) CoUninitialize();
  }
};

struct MediaControls::CoverDecodeState
    : public std::enable_shared_from_this<MediaControls::CoverDecodeState> {
  struct Completed {
    uint64_t generation = 0;
    std::string key;
    std::vector<DWORD> pixels;
    bool ok = false;
  };

  std::mutex mutex;
  HWND window = nullptr;
  bool shutting_down = false;
  bool worker_running = false;
  bool has_pending = false;
  uint64_t pending_generation = 0;
  std::string pending_path;
  std::string pending_key;
  std::optional<Completed> completed;

  static void Shutdown(std::shared_ptr<CoverDecodeState>& state) {
    if (!state) return;
    {
      std::lock_guard<std::mutex> lock(state->mutex);
      state->shutting_down = true;
      state->window = nullptr;
      state->has_pending = false;
      state->completed.reset();
    }
    state.reset();
  }

  void Submit(uint64_t generation, std::string path, std::string key) {
    bool should_start = false;
    {
      std::lock_guard<std::mutex> lock(mutex);
      if (shutting_down || !window) return;
      pending_generation = generation;
      pending_path = std::move(path);
      pending_key = std::move(key);
      has_pending = true;
      if (!worker_running) {
        worker_running = true;
        should_start = true;
      }
    }
    if (!should_start) return;
    auto owner = std::make_unique<std::shared_ptr<CoverDecodeState>>(shared_from_this());
    if (TrySubmitThreadpoolCallback(DecodeWorker, owner.get(), nullptr)) {
      owner.release();
    } else {
      std::lock_guard<std::mutex> lock(mutex);
      worker_running = false;
      has_pending = false;
    }
  }

  static void CALLBACK DecodeWorker(PTP_CALLBACK_INSTANCE instance, void* context) {
    CallbackMayRunLong(instance);
    const std::unique_ptr<std::shared_ptr<CoverDecodeState>> owner(
        static_cast<std::shared_ptr<CoverDecodeState>*>(context));
    (*owner)->Run();
  }

  void Run() {
    const HRESULT com_hr = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    const bool should_uninit = SUCCEEDED(com_hr);
    for (;;) {
      uint64_t generation = 0;
      std::string utf8_path;
      std::string key;
      HWND target = nullptr;
      {
        std::lock_guard<std::mutex> lock(mutex);
        if (shutting_down || !window || !has_pending) {
          worker_running = false;
          has_pending = false;
          break;
        }
        has_pending = false;
        generation = pending_generation;
        utf8_path = std::move(pending_path);
        key = std::move(pending_key);
        target = window;
      }
      std::vector<DWORD> pixels;
      bool ok = false;
      try {
        const std::wstring wide_path(winrt::to_hstring(utf8_path));
        ok = DecodeTaskbarCoverWic(wide_path, pixels);
      } catch (...) {
        ok = false;
        pixels.clear();
      }
      bool post_result = false;
      {
        std::lock_guard<std::mutex> lock(mutex);
        if (!shutting_down && window && (!has_pending || pending_generation == generation)) {
          completed = Completed{generation, std::move(key), std::move(pixels), ok};
          target = window;
          post_result = true;
        }
      }
      if (post_result && target) {
        PostMessage(target, kTaskbarCoverReady, 0, 0);
      }
    }
    if (should_uninit) CoUninitialize();
  }
};

namespace {
const flutter::EncodableValue* Find(const flutter::EncodableMap& map, const char* key) {
  auto it = map.find(flutter::EncodableValue(key)); return it == map.end() ? nullptr : &it->second;
}
template <typename T>
const T* Field(const flutter::EncodableMap& map, const char* key) {
  return std::get_if<T>(Find(map, key));
}
std::string_view TextView(const flutter::EncodableMap& map, const char* key) {
  const auto text = Field<std::string>(map, key);
  return text ? std::string_view(*text) : std::string_view{};
}
bool Flag(const flutter::EncodableMap& map, const char* key) {
  const auto flag = Field<bool>(map, key);
  return flag && *flag;
}
void UpdateIconicBitmaps(HWND window, bool had_cover, bool has_cover) {
  if (had_cover != has_cover) {
    const BOOL enabled = has_cover ? TRUE : FALSE;
    DwmSetWindowAttribute(window, DWMWA_HAS_ICONIC_BITMAP, &enabled, sizeof(enabled));
    DwmSetWindowAttribute(window, DWMWA_FORCE_ICONIC_REPRESENTATION, &enabled, sizeof(enabled));
  }
  if (had_cover || has_cover) DwmInvalidateIconicBitmaps(window);
}
}
MediaControls::MediaControls(HWND window) : window_(window) {
  cover_decode_state_ = std::make_shared<CoverDecodeState>();
  cover_decode_state_->window = window_;
  if (SetPropW(window_, kPreviewOwner, this)) {
    window_minmax_hook_ = SetWindowsHookExW(WH_CBT, BeforeWindowMinMax, nullptr,
                                           GetCurrentThreadId());
    if (!window_minmax_hook_) RemovePropW(window_, kPreviewOwner);
  }
}

LRESULT CALLBACK MediaControls::BeforeWindowMinMax(int code, WPARAM wp, LPARAM lp) {
  if (code == HCBT_MINMAX) {
    const auto command = LOWORD(lp);
    if (command == SW_MINIMIZE || command == SW_SHOWMINIMIZED ||
        command == SW_SHOWMINNOACTIVE || command == SW_FORCEMINIMIZE) {
      const auto window = reinterpret_cast<HWND>(wp);
      if (const auto owner = static_cast<MediaControls*>(
              GetPropW(window, kPreviewOwner))) {
        if (owner->thumbnail_cover_.empty()) return CallNextHookEx(nullptr, code, wp, lp);
        // Once minimized, even full-content capture can return a blank surface.
        owner->CaptureWindowPreview(true);
      }
    }
  }
  return CallNextHookEx(nullptr, code, wp, lp);
}

void MediaControls::EnsureHotkeysRegistered() {
  if (hotkeys_registered_) return;
  hotkeys_registered_ = true;
  for (int i = 0; i < 4; ++i) {
    hotkeys_[i] = RegisterHotKey(window_, kControlId + i,
        MOD_CONTROL | MOD_ALT | MOD_NOREPEAT, kHotkeyKeys[i]) != FALSE;
  }
}
void MediaControls::Initialize() {
  if (initialized_) return;
  initialized_ = true;
  try {
    auto interop = winrt::get_activation_factory<SystemMediaTransportControls, ISystemMediaTransportControlsInterop>();
    winrt::check_hresult(interop->GetForWindow(window_, winrt::guid_of<SystemMediaTransportControls>(), winrt::put_abi(controls_)));
    controls_.IsEnabled(false);
    controls_.IsPlayEnabled(true); controls_.IsPauseEnabled(true);
    const HWND window = window_;
    button_token_ = controls_.ButtonPressed([window](auto const&, auto const& args) {
      PostMessage(window, kMediaAction, static_cast<WPARAM>(args.Button()), 0);
    });
  } catch (const winrt::hresult_error& e) {
    controls_ = nullptr;
    const auto message = "DoujinAudio: SMTC unavailable: " + winrt::to_string(e.message()) + "\n";
    OutputDebugStringA(message.c_str());
    std::cerr << message;
  }
  // CoreAudio endpoint discovery is not HWND-affine; run it off the UI thread.
  endpoint_state_ = std::make_shared<EndpointState>();
  endpoint_state_->window = window_;
  auto owner = std::make_unique<std::shared_ptr<EndpointState>>(endpoint_state_);
  if (TrySubmitThreadpoolCallback(EndpointState::InitWorker, owner.get(), nullptr)) {
    owner.release();
  } else {
    endpoint_state_->InitializeInBackground(/*allow_changed_mode=*/true);
  }
  EnsureHotkeysRegistered();
  if (pending_session_) {
    auto pending = std::move(*pending_session_);
    pending_session_.reset();
    ApplySession(pending.selected, pending.playing);
  }
}
MediaControls::~MediaControls() {
  ResetTimeline();
  if (window_minmax_hook_) {
    RemovePropW(window_, kPreviewOwner);
    UnhookWindowsHookEx(window_minmax_hook_);
  }
  if (window_preview_) DeleteObject(window_preview_);
  for (int i = 0; i < 4; ++i) {
    if (hotkeys_[i]) UnregisterHotKey(window_, kControlId + i);
  }
  for (auto& icon : button_icons_) {
    if (icon) {
      DestroyIcon(icon);
      icon = nullptr;
    }
  }
  CoverDecodeState::Shutdown(cover_decode_state_);
  if (endpoint_state_) {
    Microsoft::WRL::ComPtr<IAgileReference> agile;
    Microsoft::WRL::ComPtr<EndpointNotifications> listener;
    {
      std::lock_guard<std::mutex> lock(endpoint_state_->mutex);
      endpoint_state_->shutting_down = true;
      agile = std::move(endpoint_state_->agile_endpoints);
      listener = std::move(endpoint_state_->listener);
    }
    if (listener) {
      listener->SetDefaultChangedCallback(nullptr);
      listener->InvalidateWindow();
    }
    if (agile && listener) {
      Microsoft::WRL::ComPtr<IMMDeviceEnumerator> endpoints;
      if (SUCCEEDED(agile->Resolve(IID_PPV_ARGS(&endpoints))) && endpoints) {
        endpoints->UnregisterEndpointNotificationCallback(listener.Get());
      }
    }
    agile.Reset();
    listener.Reset();
    endpoint_state_.reset();
  }
  if (controls_) {
    try {
      controls_.ButtonPressed(button_token_);
      controls_.IsEnabled(false);
    } catch (const winrt::hresult_error&) {}
  }
}
void MediaControls::UpdateProgress() {
  if (!taskbar_) return;
  const auto state = duration_ms_ <= 0 ? TBPF_NOPROGRESS
      : timeline_playing_ ? TBPF_NORMAL : TBPF_PAUSED;
  if (progress_state_ != state) {
    if (FAILED(taskbar_->SetProgressState(window_, state))) return;
    progress_state_ = state;
    progress_percent_ = -1;
  }
  if (state == TBPF_NOPROGRESS) return;
  const int percent = static_cast<int>(position_ms_ * 100 / duration_ms_);
  if (percent != progress_percent_ &&
      SUCCEEDED(taskbar_->SetProgressValue(window_, position_ms_, duration_ms_))) {
    progress_percent_ = percent;
  }
}

void MediaControls::ResetTimeline() {
  if (controls_ && position_token_) {
    try {
      controls_.PlaybackPositionChangeRequested(*position_token_);
    } catch (const winrt::hresult_error&) {}
    position_token_.reset();
  }
  if (controls_ && duration_ms_ > 0) {
    try {
      controls_.UpdateTimelineProperties(SystemMediaTransportControlsTimelineProperties{});
    } catch (const winrt::hresult_error&) {}
  }
  duration_ms_ = position_ms_ = 0;
  timeline_revision_ = 0;
  UpdateProgress();
}

void MediaControls::UpdateTimeline(int64_t position, int64_t duration,
                                   bool playing, int revision) {
  if (duration <= 0 || private_playback_) {
    ResetTimeline();
    return;
  }
  if (timeline_revision_ != revision) {
    ResetTimeline();
    timeline_revision_ = revision;
  }
  duration_ms_ = duration;
  position_ms_ = std::clamp<int64_t>(position, 0, duration);
  timeline_playing_ = playing;
  UpdateProgress();
  if (!controls_ || !active_) return;
  try {
    using winrt::Windows::Foundation::TimeSpan;
    SystemMediaTransportControlsTimelineProperties timeline;
    timeline.StartTime(TimeSpan::zero());
    timeline.MinSeekTime(TimeSpan::zero());
    timeline.EndTime(TimeSpan{duration_ms_ * 10000});
    timeline.MaxSeekTime(timeline.EndTime());
    timeline.Position(TimeSpan{position_ms_ * 10000});
    controls_.UpdateTimelineProperties(timeline);
    if (!position_token_) {
      position_token_ = controls_.PlaybackPositionChangeRequested(
          [window = window_, revision](auto const&, auto const& args) {
            const auto ms = args.RequestedPlaybackPosition().count() / 10000;
            PostMessageW(window, kMediaSeek, static_cast<WPARAM>(revision),
                         static_cast<LPARAM>(ms));
          });
    }
  } catch (const winrt::hresult_error&) {}
}

void MediaControls::Clear() {
  ResetTimeline();
  pending_session_.reset();
  any_playing_ = false;
  private_playback_ = false;
  SetThumbnailCover(nullptr, nullptr);
  if (!active_ && !metadata_ready_ && (!controls_ || !smtc_enabled_)) return;
  active_ = false;
  has_next_ = false;
  has_previous_ = false;
  if (controls_) {
    try {
      if (smtc_enabled_) {
        controls_.IsEnabled(false);
        smtc_enabled_ = false;
      }
      controls_.DisplayUpdater().ClearAll();
    } catch (const winrt::hresult_error&) {
      smtc_enabled_ = false;
      smtc_next_enabled_.reset();
      smtc_previous_enabled_.reset();
      smtc_status_.reset();
    }
  }
  metadata_ready_ = false;
  title_.clear(); subtitle_.clear(); art_path_.clear();
  UpdateThumbnailButtons();
}
flutter::EncodableMap MediaControls::HotkeyStatus() {
  EnsureHotkeysRegistered();
  flutter::EncodableMap status;
  for (int i = 0; i < 4; ++i) {
    status.emplace(flutter::EncodableValue(kHotkeyActions[i]), flutter::EncodableValue(hotkeys_[i]));
  }
  return status;
}
std::optional<std::string> MediaControls::HandleMessage(UINT message, WPARAM wp,
                                                        LPARAM lp) {
  if (message == kMediaSeek) {
    if (!active_ || private_playback_ || !position_token_ ||
        wp != static_cast<WPARAM>(timeline_revision_)) return std::string();
    return "seek:" + std::to_string(timeline_revision_) + ":" +
           std::to_string(std::clamp<int64_t>(lp, 0, duration_ms_));
  }
  if (message == kMediaAction) {
    using Button = SystemMediaTransportControlsButton;
    switch (static_cast<Button>(wp)) {
      case Button::Play: return "play";
      case Button::Pause: case Button::Stop: return "pause";
      case Button::Next: return "next";
      case Button::Previous: return "previous";
      default: return std::string();
    }
  }
  if (message == kAudioEndpointChanged) {
    if (wp == 1) return "audioOutputChanged";
    Microsoft::WRL::ComPtr<EndpointNotifications> listener;
    if (endpoint_state_) {
      std::lock_guard<std::mutex> lock(endpoint_state_->mutex);
      listener = endpoint_state_->listener;
    }
    if (listener && listener->ConsumeDisconnect()) {
      return "deviceDisconnected";
    }
    return std::string();
  }
  if (message == kTaskbarCoverReady) {
    std::optional<CoverDecodeState::Completed> result;
    if (cover_decode_state_) {
      std::lock_guard<std::mutex> lock(cover_decode_state_->mutex);
      result = std::move(cover_decode_state_->completed);
      cover_decode_state_->completed.reset();
    }
    if (result && result->generation == cover_generation_) {
      pending_cover_key_.clear();
      if (!private_playback_ && (active_ || pending_session_.has_value())) {
        if (result->ok) {
          ApplyDecodedThumbnailCover(std::move(result->pixels), result->key);
        } else {
          SetThumbnailCover(nullptr, nullptr);
        }
      }
    }
    return std::string();
  }
  if (message == kTaskbarButtonCreated) {
    // Explorer creates a new toolbar after restart or restoring from the tray.
    thumbnail_added_ = false;
    taskbar_dark_ = TaskbarUsesDarkTheme();
    progress_state_.reset();
    taskbar_.Reset();
    if (SUCCEEDED(CoCreateInstance(CLSID_TaskbarList, nullptr,
        CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&taskbar_)))) {
      if (FAILED(taskbar_->HrInit())) taskbar_.Reset();
    }
    UpdateProgress();
    UpdateThumbnailButtons();
    if (!thumbnail_cover_.empty()) {
      UpdateIconicBitmaps(window_, false, true);
    }
    return std::string();
  }
  if (message == WM_THEMECHANGED ||
      (message == WM_SETTINGCHANGE &&
       lp != 0 &&
       _wcsicmp(reinterpret_cast<const wchar_t*>(lp), L"ImmersiveColorSet") == 0)) {
    const bool dark = TaskbarUsesDarkTheme();
    if (dark != taskbar_dark_) {
      taskbar_dark_ = dark;
      UpdateThumbnailButtons();
    }
  }
  if (message == WM_DWMSENDICONICTHUMBNAIL && !thumbnail_cover_.empty()) {
    SupplyThumbnail(HIWORD(lp), LOWORD(lp));
    return std::string();
  }
  if (message == WM_DWMSENDICONICLIVEPREVIEWBITMAP && !thumbnail_cover_.empty()) {
    if (private_playback_) {
      const auto bitmap = RenderPreviewBitmap(kCoverWidth, kCoverHeight, false,
          [](HDC dc) { return PatBlt(dc, 0, 0, kCoverWidth, kCoverHeight, BLACKNESS) != FALSE; });
      if (bitmap) {
        DwmSetIconicLivePreviewBitmap(window_, bitmap, nullptr, 0);
        DeleteObject(bitmap);
      }
      return std::string();
    }
    CaptureWindowPreview();
    if (window_preview_) {
      DwmSetIconicLivePreviewBitmap(window_, window_preview_, nullptr, 0);
      return std::string();
    }
  }
  int action = -1;
  if (message == WM_HOTKEY && wp >= kControlId && wp < kControlId + 4) {
    action = static_cast<int>(wp) - kControlId;
    if (!hotkeys_[action]) return std::string();
    // The application decides whether a restored or non-notified session can act.
    return kHotkeyActions[action];
  } else if (message == WM_COMMAND && HIWORD(wp) == THBN_CLICKED &&
      LOWORD(wp) >= kControlId && LOWORD(wp) < kControlId + 3) {
    action = LOWORD(wp) - kControlId;
    if (action == 0 && active_) return "taskbarToggle";
  }
  if (action < 0) return std::nullopt;
  if (!active_ ||
      (action == 1 && !has_previous_) ||
      (action == 2 && !has_next_)) return std::string();
  return kHotkeyActions[action];
}
HICON MediaControls::CachedButtonIcon(int button, bool playing, bool dark) {
  const int glyph = button == 0 ? 0 : (button == 2 ? 1 : (playing ? 2 : 3));
  const size_t slot = static_cast<size_t>((dark ? 4 : 0) + glyph);
  if (!button_icons_[slot]) {
    button_icons_[slot] = ButtonIcon(button, playing, dark);
  }
  return button_icons_[slot];
}

void MediaControls::SetThumbnailLabels(const std::array<std::wstring, 4>& labels) {
  if (thumbnail_labels_ == labels) return;
  thumbnail_labels_ = labels;
  thumbnail_button_mask_.reset();
  UpdateThumbnailButtons();
}

void MediaControls::UpdateThumbnailButtons() {
  if (!taskbar_) return;
  const bool playing = CanToggle() && any_playing_;
  const bool available[] = {CanSkipPrevious(), CanToggle(), CanSkipNext()};
  const uint32_t next_mask =
      (playing ? 1u : 0u) |
      (available[0] ? 2u : 0u) |
      (available[1] ? 4u : 0u) |
      (available[2] ? 8u : 0u) |
      (taskbar_dark_ ? 16u : 0u);
  if (thumbnail_added_ && thumbnail_button_mask_ == next_mask) return;
  const wchar_t* tips[] = {thumbnail_labels_[0].c_str(),
      thumbnail_labels_[playing ? 2 : 1].c_str(), thumbnail_labels_[3].c_str()};
  const UINT ids[] = {kControlId + 1, kControlId, kControlId + 2};
  THUMBBUTTON buttons[3]{};
  for (int i = 0; i < 3; ++i) {
    buttons[i].dwMask = THB_ICON | THB_TOOLTIP | THB_FLAGS;
    buttons[i].iId = ids[i];
    buttons[i].hIcon = CachedButtonIcon(i, playing, taskbar_dark_);
    wcsncpy_s(buttons[i].szTip, tips[i], _TRUNCATE);
    // Keep the requested glyph color even when there is no adjacent track.
    buttons[i].dwFlags = available[i] ? THBF_ENABLED : THBF_NONINTERACTIVE;
  }
  const auto result = thumbnail_added_
      ? taskbar_->ThumbBarUpdateButtons(window_, 3, buttons)
      : taskbar_->ThumbBarAddButtons(window_, 3, buttons);
  if (SUCCEEDED(result)) { thumbnail_added_ = true; thumbnail_button_mask_ = next_mask; }
}

void MediaControls::SetThumbnailCoverPath(const std::string& path,
                                          const std::string* cover_key) {
  if (private_playback_) return;
  const std::string& key = (cover_key && !cover_key->empty()) ? *cover_key : path;
  if ((!thumbnail_cover_.empty() && thumbnail_cover_key_ == key) ||
      pending_cover_key_ == key) {
    return;
  }
  ++cover_generation_;
  pending_cover_key_ = key;
  if (cover_decode_state_) {
    cover_decode_state_->Submit(cover_generation_, path, key);
  }
}

void MediaControls::ApplyDecodedThumbnailCover(std::vector<DWORD> pixels,
                                               const std::string& cover_key) {
  if (pixels.size() != static_cast<size_t>(kCoverWidth) * kCoverHeight) return;
  const bool had_cover = !thumbnail_cover_.empty();
  thumbnail_cover_hash_.reset();
  thumbnail_cover_key_ = cover_key;
  thumbnail_cover_ = std::move(pixels);
  UpdateIconicBitmaps(window_, had_cover, true);
}

void MediaControls::SetThumbnailCover(const flutter::EncodableValue* cover,
                                      const std::string* cover_key) {
  const bool had_cover = !thumbnail_cover_.empty();
  if (cover_key && !cover_key->empty() && had_cover &&
      thumbnail_cover_key_ == *cover_key) {
    return;
  }
  ++cover_generation_;
  pending_cover_key_.clear();
  const auto bytes = cover ? std::get_if<std::vector<uint8_t>>(cover) : nullptr;
  if (private_playback_) {
    thumbnail_cover_hash_.reset();
    thumbnail_cover_key_.clear();
    thumbnail_cover_.assign(kCoverWidth * kCoverHeight, 0xff202124);
  } else if (bytes && bytes->size() == kCoverWidth * kCoverHeight * 4) {
    if (!cover_key || cover_key->empty()) {
      const uint64_t hash = HashBytes(bytes->data(), bytes->size());
      if (had_cover && thumbnail_cover_hash_ == hash) return;
      thumbnail_cover_hash_ = hash;
    } else {
      thumbnail_cover_hash_.reset();
    }
    thumbnail_cover_.resize(kCoverWidth * kCoverHeight);
    for (size_t i = 0; i < thumbnail_cover_.size(); ++i) {
      const auto pixel = bytes->data() + 4 * i;
      thumbnail_cover_[i] = 0xff000000 | (DWORD{pixel[0]} << 16) |
                            (DWORD{pixel[1]} << 8) | DWORD{pixel[2]};
    }
    thumbnail_cover_key_ = cover_key ? *cover_key : "";
  } else {
    thumbnail_cover_hash_.reset();
    thumbnail_cover_key_.clear();
    if (!had_cover) return;
    thumbnail_cover_.clear();
  }
  const bool has_cover = !thumbnail_cover_.empty();
  if ((private_playback_ || !has_cover) && window_preview_) {
    DeleteObject(window_preview_);
    window_preview_ = nullptr;
    window_preview_width_ = 0;
    window_preview_height_ = 0;
    window_preview_tick_ = 0;
  }
  UpdateIconicBitmaps(window_, had_cover, has_cover);
}

void MediaControls::SupplyThumbnail(int max_width, int max_height) {
  const int scale = std::min({max_width / 4, max_height / 3, kCoverWidth / 4});
  const int width = scale * 4;
  const int height = scale * 3;
  const auto bitmap = RenderPreviewBitmap(width, height, false, [&](HDC dc) {
    const auto source = ThumbnailBitmapInfo(kCoverWidth, kCoverHeight);
    SetStretchBltMode(dc, HALFTONE);
    SetBrushOrgEx(dc, 0, 0, nullptr);
    return StretchDIBits(dc, 0, 0, width, height, 0, 0, kCoverWidth, kCoverHeight,
                         thumbnail_cover_.data(), &source, DIB_RGB_COLORS,
                         SRCCOPY) > 0;
  });
  if (bitmap) {
    DwmSetIconicThumbnail(window_, bitmap, 0);
    DeleteObject(bitmap);
  }
}

void MediaControls::CaptureWindowPreview(bool force) {
  if (private_playback_ || capturing_window_preview_ || IsIconic(window_) ||
      !IsWindowVisible(window_)) return;
  RECT client{};
  if (!GetClientRect(window_, &client)) return;
  if (client.right <= 0 || client.bottom <= 0) return;
  constexpr ULONGLONG kPreviewReuseMs = 2000;
  const ULONGLONG now = GetTickCount64();
  if (!force && window_preview_ &&
      window_preview_width_ == client.right &&
      window_preview_height_ == client.bottom &&
      now - window_preview_tick_ < kPreviewReuseMs) {
    return;
  }
  capturing_window_preview_ = true;
  const auto bitmap = RenderPreviewBitmap(client.right, client.bottom, true,
      [&](HDC dc) {
        // The full-content flag includes the Flutter child surface.
        return PrintWindow(window_, dc, PW_CLIENTONLY | PW_RENDERFULLCONTENT) != FALSE;
      });
  capturing_window_preview_ = false;
  if (bitmap) {
    if (window_preview_) DeleteObject(window_preview_);
    window_preview_ = bitmap;
    window_preview_width_ = client.right;
    window_preview_height_ = client.bottom;
    window_preview_tick_ = now;
  }
}

void MediaControls::Update(const flutter::EncodableMap& payload) {
  const auto items = Field<flutter::EncodableList>(payload, "items");
  if (!items) throw std::invalid_argument("items");
  const flutter::EncodableMap* selected = nullptr;
  const auto main_id = TextView(payload, "mainSessionId");
  bool any_playing = false;
  bool selected_playing = false;
  bool matched = false;
  // SMTC follows one session. Power and the taskbar reflect all sessions,
  // including those after the selected one in the payload.
  for (const auto& item : *items) {
    const auto map = std::get_if<flutter::EncodableMap>(&item);
    if (!map) throw std::invalid_argument("items");
    const auto id = Field<std::string>(*map, "id");
    if (!id || id->empty()) throw std::invalid_argument("id");
    if (!Field<std::string>(*map, "title")) throw std::invalid_argument("title");
    const auto playing = Field<bool>(*map, "playing");
    if (!playing) throw std::invalid_argument("playing");
    if (!Field<bool>(*map, "hasPrevious")) throw std::invalid_argument("hasPrevious");
    if (!Field<bool>(*map, "hasNext")) throw std::invalid_argument("hasNext");
    any_playing |= *playing;
    if (!matched) {
      matched = std::string_view(*id) == main_id;
      if (!selected || matched) {
        selected = map;
        selected_playing = *playing;
      }
    }
  }
  if (!selected) { Clear(); return; }
  any_playing_ = any_playing;
  const bool privacy = Flag(payload, "privatePlayback");
  if (privacy != private_playback_) {
    private_playback_ = privacy;
    if (privacy) ResetTimeline();
    SetThumbnailCover(nullptr, nullptr);
  }
  if (!privacy) {
    const auto key = Field<std::string>(payload, "taskbarCoverKey");
    if (const auto cover_path_val = Find(payload, "taskbarCoverPath")) {
      const auto cover_path = std::get_if<std::string>(cover_path_val);
      if (cover_path && !cover_path->empty()) {
        SetThumbnailCoverPath(*cover_path, key);
      } else {
        SetThumbnailCover(nullptr, nullptr);
      }
    } else if (const auto cover = Find(payload, "taskbarCover")) {
      SetThumbnailCover(cover, key);
    }
  }
  if (!initialized_) {
    pending_session_ = PendingSession{*selected, selected_playing};
    return;
  }
  ApplySession(*selected, selected_playing);
}

void MediaControls::ApplySession(const flutter::EncodableMap& selected, bool playing) {
  const auto status = playing ? MediaPlaybackStatus::Playing : MediaPlaybackStatus::Paused;
  const auto title = TextView(selected, "title");
  const auto subtitle = TextView(selected, "subtitle");
  const auto art = TextView(selected, "artPath");
  const bool first_activation = !active_;
  active_ = true;
  if (first_activation && duration_ms_ > 0) {
    UpdateTimeline(position_ms_, duration_ms_, timeline_playing_, timeline_revision_);
  }
  has_next_ = Flag(selected, "hasNext");
  has_previous_ = Flag(selected, "hasPrevious");
  UpdateThumbnailButtons();
  if (!controls_) return;
  try {
    const auto update = [](auto& cached, auto value, auto setter) {
      if (cached == value) return;
      setter(value);
      cached = value;
    };
    update(smtc_enabled_, true, [this](bool value) { controls_.IsEnabled(value); });
    update(smtc_next_enabled_, has_next_, [this](bool value) { controls_.IsNextEnabled(value); });
    update(smtc_previous_enabled_, has_previous_, [this](bool value) { controls_.IsPreviousEnabled(value); });
    update(smtc_status_, status, [this](auto value) { controls_.PlaybackStatus(value); });
    const bool title_changed = !metadata_ready_ || title_ != title;
    const bool subtitle_changed = !metadata_ready_ || subtitle_ != subtitle;
    const bool art_changed = !metadata_ready_ || art_path_ != art;
    if (!title_changed && !subtitle_changed && !art_changed) return;
    auto updater = controls_.DisplayUpdater();
    if (!metadata_ready_) {
      updater.Type(MediaPlaybackType::Music);
    }
    if (title_changed || subtitle_changed) {
      auto music = updater.MusicProperties();
      if (title_changed) music.Title(winrt::to_hstring(title));
      if (subtitle_changed) music.Artist(winrt::to_hstring(subtitle));
    }
    if (art_changed) {
      if (!art.empty()) {
        try {
          if (const auto uri = LocalPathToFileUri(std::string(art))) {
            updater.Thumbnail(
                winrt::Windows::Storage::Streams::RandomAccessStreamReference::CreateFromUri(
                    winrt::Windows::Foundation::Uri(*uri)));
          } else {
            updater.Thumbnail(nullptr);
          }
        } catch (const winrt::hresult_error&) {
          updater.Thumbnail(nullptr);
        }
      } else {
        updater.Thumbnail(nullptr);
      }
    }
    updater.Update();
    title_.assign(title.data(), title.size());
    subtitle_.assign(subtitle.data(), subtitle.size());
    art_path_.assign(art.data(), art.size());
    metadata_ready_ = true;
  } catch (const winrt::hresult_error&) {}
}
