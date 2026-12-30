#include "desktop_integration.h"
#include "async_reply_notifier.h"
#include "media_controls.h"
#include "subtitle_window.h"
#include "scheduled_tasks.h"
#include "network_proxy.h"
#include "../resource.h"
#include "../win32_window.h"
#include <flutter_windows.h>
#include <flutter/standard_method_codec.h>
#include <flutter/method_result_functions.h>
#include <commctrl.h>
#include <shellapi.h>
#include <shlobj.h>
#include <dwmapi.h>
#include <wincodec.h>
#include <wrl/client.h>
#include <algorithm>
#include <climits>
#include <cmath>
#include <cwchar>
#include <deque>
#include <filesystem>
#include <iostream>
#include <limits>
#include <mutex>
#include <set>
#include <stdexcept>
#include <system_error>
#include <winternl.h>
#include <windowsx.h>
#include <winrt/base.h>

namespace {
using Value = flutter::EncodableValue;
using Map = flutter::EncodableMap;
using Result = flutter::MethodResult<Value>;
void Success(Result& result, const Value& value = Value()) {
  result.Success(Value(Map{{Value("ok"),Value(true)},{Value("value"),value}}));
}
void Failure(Result& result, const std::string& code, const std::string& message) {
  const std::string resolved_code = code.empty() ? "platform_error" : code;
  const std::string resolved_message =
      message.empty() ? "Platform operation failed" : message;
  result.Success(Value(Map{
      {Value("ok"), Value(false)},
      {Value("errorCode"), Value(resolved_code)},
      {Value("error"), Value(resolved_message)},
      {Value("details"), Value()},
  }));
}
constexpr UINT kRelayoutPlayer = WM_APP + 51;
constexpr UINT kShowSystemMenu = WM_APP + 52;
constexpr UINT kTray = WM_APP + 42;
constexpr UINT kAsyncIoReply = WM_APP + 46;
constexpr UINT kDeferredInit = WM_APP + 48;
constexpr UINT kDeferredMediaInit = WM_APP + 49;
constexpr UINT kTrayRegistrationComplete = WM_APP + 50;

bool CreateImageThumbnailWic(const std::filesystem::path& source,
                             const std::filesystem::path& destination,
                             int max_edge,
                             int quality) {
  using Microsoft::WRL::ComPtr;
  ComPtr<IWICImagingFactory> factory;
  HRESULT hr = CoCreateInstance(
      CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER,
      IID_PPV_ARGS(&factory));
  if (FAILED(hr)) return false;

  ComPtr<IWICBitmapDecoder> decoder;
  hr = factory->CreateDecoderFromFilename(
      source.c_str(), nullptr, GENERIC_READ,
      WICDecodeMetadataCacheOnDemand, &decoder);
  if (FAILED(hr)) return false;

  ComPtr<IWICBitmapFrameDecode> frame;
  hr = decoder->GetFrame(0, &frame);
  if (FAILED(hr)) return false;

  // Respect EXIF orientation when present (JPEG / TIFF / WebP).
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
            case 2:
              transform = WICBitmapTransformFlipHorizontal;
              break;
            case 3:
              transform = WICBitmapTransformRotate180;
              break;
            case 4:
              transform = WICBitmapTransformFlipVertical;
              break;
            case 5:
              transform = static_cast<WICBitmapTransformOptions>(
                  WICBitmapTransformRotate90 | WICBitmapTransformFlipHorizontal);
              break;
            case 6:
              transform = WICBitmapTransformRotate90;
              break;
            case 7:
              transform = static_cast<WICBitmapTransformOptions>(
                  WICBitmapTransformRotate270 | WICBitmapTransformFlipHorizontal);
              break;
            case 8:
              transform = WICBitmapTransformRotate270;
              break;
            default:
              break;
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

  const UINT max_side = (std::max)(width, height);
  UINT target_w = width;
  UINT target_h = height;
  if (max_side > static_cast<UINT>(max_edge)) {
    const double scale =
        static_cast<double>(max_edge) / static_cast<double>(max_side);
    target_w = (std::max)(1u, static_cast<UINT>(std::lround(width * scale)));
    target_h = (std::max)(1u, static_cast<UINT>(std::lround(height * scale)));
  }

  if (target_w != width || target_h != height) {
    ComPtr<IWICBitmapScaler> scaler;
    hr = factory->CreateBitmapScaler(&scaler);
    if (FAILED(hr)) return false;
    hr = scaler->Initialize(
        pipeline.Get(), target_w, target_h, WICBitmapInterpolationModeFant);
    if (FAILED(hr)) return false;
    pipeline = scaler;
  }

  ComPtr<IWICFormatConverter> converter;
  hr = factory->CreateFormatConverter(&converter);
  if (FAILED(hr)) return false;
  hr = converter->Initialize(
      pipeline.Get(), GUID_WICPixelFormat24bppBGR,
      WICBitmapDitherTypeNone, nullptr, 0.0, WICBitmapPaletteTypeCustom);
  if (FAILED(hr)) return false;

  std::error_code ec;
  if (destination.has_parent_path()) {
    std::filesystem::create_directories(destination.parent_path(), ec);
  }

  bool committed = false;
  {
    ComPtr<IWICStream> stream;
    hr = factory->CreateStream(&stream);
    if (FAILED(hr)) return false;
    hr = stream->InitializeFromFilename(destination.c_str(), GENERIC_WRITE);
    if (FAILED(hr)) return false;

    ComPtr<IWICBitmapEncoder> encoder;
    hr = factory->CreateEncoder(GUID_ContainerFormatJpeg, nullptr, &encoder);
    if (FAILED(hr)) return false;
    hr = encoder->Initialize(stream.Get(), WICBitmapEncoderNoCache);
    if (FAILED(hr)) return false;

    ComPtr<IWICBitmapFrameEncode> encode_frame;
    ComPtr<IPropertyBag2> props;
    hr = encoder->CreateNewFrame(&encode_frame, &props);
    if (FAILED(hr)) return false;
    if (props) {
      PROPBAG2 option{};
      option.pstrName = const_cast<LPOLESTR>(L"ImageQuality");
      VARIANT var;
      VariantInit(&var);
      var.vt = VT_R4;
      var.fltVal = static_cast<float>(std::clamp(quality, 1, 100)) / 100.0f;
      props->Write(1, &option, &var);
    }
    hr = encode_frame->Initialize(props.Get());
    if (FAILED(hr)) return false;
    hr = encode_frame->SetSize(target_w, target_h);
    if (FAILED(hr)) return false;
    WICPixelFormatGUID pixel_format = GUID_WICPixelFormat24bppBGR;
    hr = encode_frame->SetPixelFormat(&pixel_format);
    if (FAILED(hr)) return false;
    hr = encode_frame->WriteSource(converter.Get(), nullptr);
    if (FAILED(hr)) return false;
    hr = encode_frame->Commit();
    if (FAILED(hr)) return false;
    hr = encoder->Commit();
    committed = SUCCEEDED(hr);
  }

  if (!committed) {
    std::filesystem::remove(destination, ec);
    return false;
  }
  const auto size = std::filesystem::file_size(destination, ec);
  if (ec || size == 0) {
    std::filesystem::remove(destination, ec);
    return false;
  }
  return true;
}
constexpr DWORD kFramelessWindowStyle = WS_POPUP | WS_CLIPCHILDREN;
const UINT kTaskbarCreated = RegisterWindowMessageW(L"TaskbarCreated");
#ifdef _DEBUG
constexpr auto kSettingsKey = L"Software\\DoujinAudio\\Debug";
#else
constexpr auto kSettingsKey = L"Software\\DoujinAudio";
#endif
const Value* Find(const Map& map, const char* key) {
  const auto it = map.find(Value(key)); return it == map.end() ? nullptr : &it->second;
}
template <typename T>
const T& Required(const Map& map, const char* key) {
  const auto value = std::get_if<T>(Find(map, key));
  if (!value) throw std::invalid_argument(key);
  return *value;
}
std::string RequiredText(const Map& map, const char* key) {
  const auto& text = Required<std::string>(map, key);
  if (text.empty()) throw std::invalid_argument(key);
  return text;
}
bool RequiredBool(const Map& map, const char* key) {
  return Required<bool>(map, key);
}
int RequiredDimension(const Map& map, const char* key, int maximum = SHRT_MAX) {
  const auto dimension = Required<int32_t>(map, key);
  if (dimension <= 0 || dimension > maximum) throw std::invalid_argument(key);
  return dimension;
}
constexpr wchar_t kRunKey[] = L"Software\\Microsoft\\Windows\\CurrentVersion\\Run";
constexpr wchar_t kRunValue[] = L"DoujinAudio";

std::wstring StartupCommand() {
  std::wstring path(32768, L'\0');
  const DWORD length = GetModuleFileNameW(nullptr, path.data(), static_cast<DWORD>(path.size()));
  if (!length || length >= path.size()) winrt::throw_last_error();
  path.resize(length);
  return L"\"" + path + L"\"";
}

bool LaunchAtStartup() {
  std::wstring value(32772, L'\0');
  DWORD bytes = static_cast<DWORD>(value.size() * sizeof(wchar_t));
  const auto status = RegGetValueW(HKEY_CURRENT_USER, kRunKey, kRunValue,
      RRF_RT_REG_SZ, nullptr, value.data(), &bytes);
  if (status == ERROR_FILE_NOT_FOUND || status == ERROR_PATH_NOT_FOUND) return false;
  winrt::check_win32(status);
  return _wcsicmp(value.c_str(), StartupCommand().c_str()) == 0;
}

void SetLaunchAtStartup(bool enabled) {
  if (!enabled) {
    const auto status = RegDeleteKeyValueW(HKEY_CURRENT_USER, kRunKey, kRunValue);
    if (status != ERROR_FILE_NOT_FOUND && status != ERROR_PATH_NOT_FOUND)
      winrt::check_win32(status);
    return;
  }
  const auto command = StartupCommand();
  // Windows Run registry values are limited to 260 characters.
  if (command.size() > 260) {
    throw std::invalid_argument("startup_command_too_long");
  }
  winrt::check_win32(RegSetKeyValueW(HKEY_CURRENT_USER, kRunKey, kRunValue, REG_SZ,
      command.c_str(), static_cast<DWORD>((command.size() + 1) * sizeof(wchar_t))));
}

int64_t Milliseconds(const Map& args, const char* key) {
  const auto value = Find(args, key);
  const auto compact = std::get_if<int32_t>(value);
  const auto ms = compact ? static_cast<int64_t>(*compact) : Required<int64_t>(args, key);
  if (ms < 0 || ms > INT64_MAX / 10000) throw std::invalid_argument(key);
  return ms;
}

void CloseNativeMenu(bool& open) {
  if (!open) return;
  open = false;
  EndMenu();
}

UINT SafeWindowDpi(HWND window) {
  const UINT dpi = window ? GetDpiForWindow(window) : 0;
  return dpi > 0 ? dpi : 96;
}
UINT SafeMonitorDpi(HMONITOR monitor, HWND fallback_window = nullptr) {
  UINT dpi = monitor ? FlutterDesktopGetDpiForMonitor(monitor) : 0;
  if (dpi == 0 && fallback_window) dpi = GetDpiForWindow(fallback_window);
  return dpi > 0 ? dpi : 96;
}
void FitMaximizedClientForMonitor(HMONITOR target_monitor, RECT& client) {
  MONITORINFO monitor{sizeof(monitor)};
  if (!target_monitor || !GetMonitorInfoW(target_monitor, &monitor)) return;
  client = monitor.rcWork;
  // An auto-hidden taskbar needs a physical pixel to receive pointer input.
  // Query this monitor explicitly, including on secondary displays.
  APPBARDATA bar{sizeof(bar)};
  for (const UINT edge : {ABE_LEFT, ABE_TOP, ABE_RIGHT, ABE_BOTTOM}) {
    bar.uEdge = edge;
    bar.rc = monitor.rcMonitor;
    if (!SHAppBarMessage(ABM_GETAUTOHIDEBAREX, &bar)) continue;
    switch (edge) {
      case ABE_LEFT: client.left = std::max(client.left, monitor.rcMonitor.left + 1); break;
      case ABE_TOP: client.top = std::max(client.top, monitor.rcMonitor.top + 1); break;
      case ABE_RIGHT: client.right = std::min(client.right, monitor.rcMonitor.right - 1); break;
      case ABE_BOTTOM: client.bottom = std::min(client.bottom, monitor.rcMonitor.bottom - 1); break;
    }
  }
}
void FitMaximizedClient(HWND window, RECT& client) {
  HMONITOR monitor = (client.right > client.left && client.bottom > client.top)
      ? MonitorFromRect(&client, MONITOR_DEFAULTTONEAREST)
      : MonitorFromWindow(window, MONITOR_DEFAULTTONEAREST);
  if (!monitor) monitor = MonitorFromWindow(window, MONITOR_DEFAULTTONEAREST);
  FitMaximizedClientForMonitor(monitor, client);
}
RTL_OSVERSIONINFOW WindowsVersion() {
  static const RTL_OSVERSIONINFOW version = [] {
    RTL_OSVERSIONINFOW info{sizeof(info)};
    const auto ntdll = GetModuleHandleW(L"ntdll.dll");
    if (!ntdll) return info;
    const auto get_version = reinterpret_cast<NTSTATUS(WINAPI*)(PRTL_OSVERSIONINFOW)>(
        GetProcAddress(ntdll, "RtlGetVersion"));
    if (!get_version || get_version(&info) != 0) {
      info = {sizeof(info)};
    }
    return info;
  }();
  return version;
}
bool IsWindowsBuildAtLeast(DWORD min_build) {
  const auto version = WindowsVersion();
  return version.dwMajorVersion > 10 ||
      (version.dwMajorVersion == 10 && version.dwBuildNumber >= min_build);
}
bool SupportsSnapLayouts() {
  return IsWindowsBuildAtLeast(22000);
}
const Map& Arguments(const flutter::MethodCall<Value>& call) {
  static const Map empty;
  auto map = call.arguments() ? std::get_if<Map>(call.arguments()) : nullptr;
  return map ? *map : empty;
}

class ScopedTrayMenuTheme {
 public:
  explicit ScopedTrayMenuTheme(bool dark) {
    struct UxThemeApi {
      SetMode set_mode = nullptr;
      Flush flush = nullptr;
    };
    static const UxThemeApi api = [] {
      UxThemeApi resolved;
      // Ordinal 135 had a different signature before Windows 10 version 1903.
      if (!IsWindowsBuildAtLeast(18362)) {
        return resolved;
      }
      // Keep uxtheme.dll pinned once resolved to avoid repeated load/unload
      // on every tray popup while ensuring cached function pointers stay valid.
      const HMODULE module =
          LoadLibraryExW(L"uxtheme.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32);
      if (!module) return resolved;
      const auto set_mode =
          reinterpret_cast<SetMode>(GetProcAddress(module, MAKEINTRESOURCEA(135)));
      const auto flush =
          reinterpret_cast<Flush>(GetProcAddress(module, MAKEINTRESOURCEA(136)));
      if (set_mode && flush) {
        resolved.set_mode = set_mode;
        resolved.flush = flush;
      } else {
        FreeLibrary(module);
      }
      return resolved;
    }();
    if (!api.set_mode) return;
    HIGHCONTRASTW contrast{sizeof(contrast)};
    if (!SystemParametersInfoW(SPI_GETHIGHCONTRAST, sizeof(contrast), &contrast, 0) ||
        (contrast.dwFlags & HCF_HIGHCONTRASTON)) {
      return;
    }

    // The native menu palette is process-wide, so restore it when the popup closes.
    set_mode_ = api.set_mode;
    flush_ = api.flush;
    previous_mode_ = set_mode_(dark ? Mode::kForceDark : Mode::kForceLight);
    flush_();
  }

  ~ScopedTrayMenuTheme() {
    if (set_mode_) {
      set_mode_(previous_mode_);
      flush_();
    }
  }

  ScopedTrayMenuTheme(const ScopedTrayMenuTheme&) = delete;
  ScopedTrayMenuTheme& operator=(const ScopedTrayMenuTheme&) = delete;

 private:
  enum class Mode { kDefault = 0, kForceDark = 2, kForceLight = 3 };
  using SetMode = Mode(WINAPI*)(Mode);
  using Flush = void(WINAPI*)();

  SetMode set_mode_ = nullptr;
  Flush flush_ = nullptr;
  Mode previous_mode_ = Mode::kDefault;
};
}  // namespace

struct DesktopIntegration::AsyncIoState {
  static constexpr int kMaxWorkers = 3;

  enum class Op {
    kOpenFolder,
    kGetStorageUsage,
    kHeadphoneOutput,
    kListAudioOutputs,
    kCreateImageThumbnail,
    kOpenReleasePage,
    kInstallUpdate,
  };

  struct Request {
    Op op = Op::kOpenFolder;
    std::unique_ptr<Result> result;
    std::filesystem::path path;
    std::filesystem::path dest_path;
    int max_edge = 0;
    int quality = 88;
    std::wstring target;
    Value value;
    std::string error;
    std::string error_code = "platform_error";
    bool completed = false;
  };
  std::mutex mutex;
  HWND window = nullptr;
  int workers = 0;
  AsyncReplyNotifier replies;
  std::deque<std::shared_ptr<Request>> queued;
  std::vector<std::shared_ptr<Request>> pending;

  static void Submit(const std::shared_ptr<AsyncIoState>& state,
                     std::shared_ptr<Request> request) {
    {
      std::lock_guard<std::mutex> lock(state->mutex);
      state->pending.push_back(request);
      state->queued.push_back(request);
      if (state->workers == kMaxWorkers) return;
      auto owner = std::make_unique<std::shared_ptr<AsyncIoState>>(state);
      if (TrySubmitThreadpoolCallback(RunWorker, owner.get(), nullptr)) {
        owner.release();
        ++state->workers;
        return;
      }
      if (state->workers > 0) return;
      state->pending.pop_back();
      state->queued.pop_back();
    }
    Failure(*request->result, "platform_error",
            "Unable to schedule desktop operation");
  }

  static void CALLBACK RunWorker(PTP_CALLBACK_INSTANCE instance, void* context) {
    CallbackMayRunLong(instance);
    const std::unique_ptr<std::shared_ptr<AsyncIoState>> owner(
        static_cast<std::shared_ptr<AsyncIoState>*>(context));
    (*owner)->RunQueuedRequests();
  }

  static void ShellOpen(const std::wstring& target) {
    SHELLEXECUTEINFOW execute{sizeof(SHELLEXECUTEINFOW)};
    // The worker has no message loop, so Shell activation must finish here
    // before its apartment is released. Slow disk/Shell calls stay off the window.
    execute.fMask = SEE_MASK_NOASYNC;
    execute.lpVerb = L"open";
    execute.lpFile = target.c_str();
    execute.nShow = SW_SHOWNORMAL;
    if (!ShellExecuteExW(&execute)) winrt::throw_last_error();
  }

  void RunQueuedRequests() {
    for (;;) {
      std::shared_ptr<Request> request;
      {
        std::lock_guard<std::mutex> lock(mutex);
        if (!window || queued.empty()) {
          --workers;
          return;
        }
        request = std::move(queued.front());
        queued.pop_front();
      }
      Value value;
      std::string error, error_code = "platform_error";
      const HRESULT apartment =
          CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE);
      try {
        if (FAILED(apartment) && apartment != RPC_E_CHANGED_MODE) {
          winrt::check_hresult(apartment);
        }
        auto is_active = [this] {
          std::lock_guard<std::mutex> lock(mutex);
          return window != nullptr;
        };
        switch (request->op) {
          case Op::kOpenFolder:
          case Op::kInstallUpdate: {
            const bool install = request->op == Op::kInstallUpdate;
            std::error_code ec;
            const auto status = std::filesystem::status(request->path, ec);
            if (ec && status.type() != std::filesystem::file_type::not_found) {
              error = ec.message();
              if (error.empty()) error = install ? "Unable to inspect installer path" : "Unable to inspect path";
              break;
            }
            const bool directory = !install && std::filesystem::is_directory(status);
            if (!directory && !std::filesystem::is_regular_file(status)) {
              error_code = "invalid_argument";
              error = "path";
              break;
            }
            if (install) {
              if (is_active()) ShellOpen(request->path.wstring());
              value = Value(Map{
                  {Value("ok"), Value(true)},
                  {Value("needsPermission"), Value(false)},
              });
              break;
            }
            if (is_active()) {
              const auto folder =
                  (directory ? request->path : request->path.parent_path()).wstring();
              ShellOpen(folder);
            }
            value = Value(true);
            break;
          }
          case Op::kListAudioOutputs: {
            flutter::EncodableList outputs;
            for (const auto& device : MediaControls::ListAudioOutputs()) {
              outputs.emplace_back(Map{
                  {Value("id"), Value(device.id)},
                  {Value("name"), Value(device.name)},
                  {Value("isHeadphone"), Value(device.is_headphone)},
                  {Value("isDefault"), Value(device.is_default)},
              });
            }
            value = Value(std::move(outputs));
            break;
          }
          case Op::kHeadphoneOutput:
            value = Value(MediaControls::DefaultHeadphoneId());
            break;
          case Op::kCreateImageThumbnail:
            value = Value(CreateImageThumbnailWic(
                request->path, request->dest_path,
                request->max_edge, request->quality));
            break;
          case Op::kGetStorageUsage: {
            PWSTR directory = nullptr;
            if (request->path.empty()) {
              winrt::check_hresult(
                  SHGetKnownFolderPath(FOLDERID_LocalAppData, 0, nullptr, &directory));
            }
            const std::unique_ptr<wchar_t, decltype(&CoTaskMemFree)> directory_guard(
                directory, CoTaskMemFree);
            ULARGE_INTEGER available{}, total{}, free{};
            const auto root = directory ? directory : request->path.c_str();
            if (!GetDiskFreeSpaceExW(root, &available, &total, &free)) {
              winrt::throw_last_error();
            }
            value = Value(Map{
                {Value("totalBytes"), Value(static_cast<int64_t>(total.QuadPart))},
                {Value("availableBytes"),
                 Value(static_cast<int64_t>(available.QuadPart))},
            });
            break;
          }
          case Op::kOpenReleasePage: {
            if (is_active()) ShellOpen(request->target);
            value = Value(true);
            break;
          }
        }
      } catch (const std::invalid_argument& e) {
        error = e.what(); error_code = "invalid_argument";
      } catch (const winrt::hresult_error& e) {
        error = winrt::to_string(e.message());
      } catch (const std::exception& e) {
        error = e.what();
      }
      if (SUCCEEDED(apartment)) CoUninitialize();
      {
        std::unique_lock<std::mutex> lock(mutex);
        if (!window) continue;
        request->value = std::move(value);
        request->error = std::move(error);
        request->error_code = std::move(error_code);
        request->completed = true;
        replies.NotifyFromWorker(lock, window, kAsyncIoReply);
      }
    }
  }
};

struct DesktopIntegration::TrayState {
  std::mutex mutex;
  HWND window = nullptr;
  std::wstring tooltip = L"Doujin Audio";
  UINT icon_dpi = 0;
  bool added = false;
  bool removed = false;
  bool pending = false;
  bool worker_running = false;

  bool IsAdded() {
    std::lock_guard<std::mutex> lock(mutex);
    return added;
  }

  static void CALLBACK AddWorker(PTP_CALLBACK_INSTANCE instance, void* context) {
    CallbackMayRunLong(instance);
    const std::unique_ptr<std::shared_ptr<TrayState>> owner(
        static_cast<std::shared_ptr<TrayState>*>(context));
    (*owner)->RunAdd();
  }

  void RunAdd() {
    for (;;) {
      HWND target = nullptr;
      UINT dpi;
      bool refresh;
      std::wstring tip;
      {
        std::lock_guard<std::mutex> lock(mutex);
        if (removed || !window || !pending) {
          pending = false;
          worker_running = false;
          return;
        }
        pending = false;
        target = window;
        dpi = icon_dpi;
        refresh = added;
        tip = tooltip;
      }
      NOTIFYICONDATAW data{};
      data.cbSize = sizeof(data);
      data.hWnd = target;
      data.uID = 1;
      data.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
      data.uCallbackMessage = kTray;
      data.hIcon = static_cast<HICON>(LoadImageW(
          GetModuleHandleW(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON), IMAGE_ICON,
          GetSystemMetricsForDpi(SM_CXSMICON, dpi),
          GetSystemMetricsForDpi(SM_CYSMICON, dpi), LR_DEFAULTCOLOR));
      wcscpy_s(data.szTip, tip.c_str());
      const bool ok = data.hIcon &&
          (Shell_NotifyIconW(refresh ? NIM_MODIFY : NIM_ADD, &data) ||
           Shell_NotifyIconW(refresh ? NIM_ADD : NIM_MODIFY, &data));
      if (data.hIcon) DestroyIcon(data.hIcon);

      bool should_delete = false;
      {
        std::lock_guard<std::mutex> lock(mutex);
        should_delete = removed && ok;
        added = !removed && !pending && ok;
        if (removed || !pending) {
          worker_running = false;
          if (!should_delete) {
            if (!removed) {
              PostMessage(target, kTrayRegistrationComplete, 0, 0);
            }
            return;
          }
        }
      }
      if (should_delete) {
        NOTIFYICONDATAW cleanup{};
        cleanup.cbSize = sizeof(cleanup);
        cleanup.hWnd = target;
        cleanup.uID = 1;
        Shell_NotifyIconW(NIM_DELETE, &cleanup);
        return;
      }
    }
  }

  static void CALLBACK RemoveWorker(PTP_CALLBACK_INSTANCE instance, void* context) {
    CallbackMayRunLong(instance);
    const std::unique_ptr<HWND> target(static_cast<HWND*>(context));
    if (!target || !*target) return;
    NOTIFYICONDATAW icon{};
    icon.cbSize = sizeof(icon);
    icon.hWnd = *target;
    icon.uID = 1;
    Shell_NotifyIconW(NIM_DELETE, &icon);
  }
};

DesktopIntegration::StartupPlacement DesktopIntegration::RestoreStartupPlacement(HWND window) {
  StartupPlacement result;
  WINDOWPLACEMENT saved{sizeof(WINDOWPLACEMENT)};
  DWORD bytes = sizeof(saved);
  if (RegGetValueW(HKEY_CURRENT_USER,kSettingsKey,L"WindowPlacement",RRF_RT_REG_BINARY,nullptr,&saved,&bytes) == ERROR_SUCCESS && bytes == sizeof(saved)) {
    // WINDOWPLACEMENT.rcNormalPosition uses workspace coordinates relative to
    // the monitor's own work-area origin (rcWork.left - rcMonitor.left,
    // rcWork.top - rcMonitor.top). Match saved bounds against each monitor's
    // workspace rect so asymmetric taskbars on primary/secondary monitors never
    // shift valid coordinates.
    struct MonitorMatch {
      HMONITOR monitor = nullptr;
      MONITORINFO info{sizeof(MONITORINFO)};
      LONG64 best_overlap = -1;
      LONG64 best_distance_sq = (std::numeric_limits<LONG64>::max)();
      RECT target_rect{};
    } match;
    match.target_rect = saved.rcNormalPosition;
    EnumDisplayMonitors(
        nullptr, nullptr,
        [](HMONITOR hmon, HDC, LPRECT, LPARAM lparam) -> BOOL {
          auto* state = reinterpret_cast<MonitorMatch*>(lparam);
          MONITORINFO mi{sizeof(mi)};
          if (!GetMonitorInfoW(hmon, &mi)) return TRUE;
          const LONG64 offset_x =
              static_cast<LONG64>(mi.rcWork.left) - static_cast<LONG64>(mi.rcMonitor.left);
          const LONG64 offset_y =
              static_cast<LONG64>(mi.rcWork.top) - static_cast<LONG64>(mi.rcMonitor.top);
          const LONG64 ws_left = static_cast<LONG64>(mi.rcWork.left) - offset_x;
          const LONG64 ws_top = static_cast<LONG64>(mi.rcWork.top) - offset_y;
          const LONG64 ws_right = static_cast<LONG64>(mi.rcWork.right) - offset_x;
          const LONG64 ws_bottom = static_cast<LONG64>(mi.rcWork.bottom) - offset_y;
          const LONG64 t_left = static_cast<LONG64>(state->target_rect.left);
          const LONG64 t_top = static_cast<LONG64>(state->target_rect.top);
          const LONG64 t_right = static_cast<LONG64>(state->target_rect.right);
          const LONG64 t_bottom = static_cast<LONG64>(state->target_rect.bottom);
          const LONG64 inter_w =
              std::max<LONG64>(0, std::min(t_right, ws_right) - std::max(t_left, ws_left));
          const LONG64 inter_h =
              std::max<LONG64>(0, std::min(t_bottom, ws_bottom) - std::max(t_top, ws_top));
          const LONG64 overlap = inter_w * inter_h;
          LONG64 dx = 0;
          if (t_right < ws_left) {
            dx = ws_left - t_right;
          } else if (t_left > ws_right) {
            dx = t_left - ws_right;
          }
          LONG64 dy = 0;
          if (t_bottom < ws_top) {
            dy = ws_top - t_bottom;
          } else if (t_top > ws_bottom) {
            dy = t_top - ws_bottom;
          }
          constexpr LONG64 kMaxDist = 1LL << 30;
          dx = std::min(dx, kMaxDist);
          dy = std::min(dy, kMaxDist);
          const LONG64 dist_sq = dx * dx + dy * dy;
          if (overlap > state->best_overlap ||
              (overlap == state->best_overlap && dist_sq < state->best_distance_sq)) {
            state->monitor = hmon;
            state->info = mi;
            state->best_overlap = overlap;
            state->best_distance_sq = dist_sq;
          }
          return TRUE;
        },
        reinterpret_cast<LPARAM>(&match));
    HMONITOR target_monitor = match.monitor;
    MONITORINFO monitor = match.info;
    bool has_monitor_info = target_monitor != nullptr;
    if (!has_monitor_info) {
      target_monitor =
          MonitorFromRect(&saved.rcNormalPosition, MONITOR_DEFAULTTONEAREST);
      monitor.cbSize = sizeof(monitor);
      has_monitor_info =
          target_monitor != nullptr && GetMonitorInfoW(target_monitor, &monitor);
    }
    const UINT dpi = SafeMonitorDpi(target_monitor, window);
    DWORD saved_dpi = dpi, dpi_bytes = sizeof(saved_dpi);
    RegGetValueW(HKEY_CURRENT_USER,kSettingsKey,L"WindowDpi",RRF_RT_REG_DWORD,nullptr,&saved_dpi,&dpi_bytes);
    if (saved_dpi == 0) saved_dpi = dpi;
    auto& normal = saved.rcNormalPosition;
    const LONG64 raw_width = std::clamp<LONG64>(
        static_cast<LONG64>(normal.right) - static_cast<LONG64>(normal.left),
        0, 1LL << 24);
    const LONG64 raw_height = std::clamp<LONG64>(
        static_cast<LONG64>(normal.bottom) - static_cast<LONG64>(normal.top),
        0, 1LL << 24);
    LONG width = std::max(MulDiv(960, dpi, 96), MulDiv(static_cast<int>(raw_width), dpi, saved_dpi));
    LONG height = std::max(MulDiv(600, dpi, 96), MulDiv(static_cast<int>(raw_height), dpi, saved_dpi));
    if (has_monitor_info) {
      const auto& work = monitor.rcWork;
      const LONG64 offset_x =
          static_cast<LONG64>(work.left) - static_cast<LONG64>(monitor.rcMonitor.left);
      const LONG64 offset_y =
          static_cast<LONG64>(work.top) - static_cast<LONG64>(monitor.rcMonitor.top);
      const LONG work_width = std::max<LONG>(1, work.right - work.left);
      const LONG work_height = std::max<LONG>(1, work.bottom - work.top);
      width = std::min(width, work_width);
      height = std::min(height, work_height);
      const LONG64 screen_left = static_cast<LONG64>(normal.left) + offset_x;
      const LONG64 screen_top = static_cast<LONG64>(normal.top) + offset_y;
      const LONG64 clamped_left = std::clamp<LONG64>(
          screen_left, work.left, std::max<LONG64>(work.left, static_cast<LONG64>(work.right) - width));
      const LONG64 clamped_top = std::clamp<LONG64>(
          screen_top, work.top, std::max<LONG64>(work.top, static_cast<LONG64>(work.bottom) - height));
      const LONG64 restored_left = clamped_left - offset_x;
      const LONG64 restored_top = clamped_top - offset_y;
      constexpr LONG64 kLongMin = (std::numeric_limits<LONG>::min)();
      constexpr LONG64 kLongMax = (std::numeric_limits<LONG>::max)();
      normal.left = static_cast<LONG>(std::clamp<LONG64>(restored_left, kLongMin, kLongMax));
      normal.top = static_cast<LONG>(std::clamp<LONG64>(restored_top, kLongMin, kLongMax));
      normal.right = static_cast<LONG>(std::clamp<LONG64>(restored_left + width, kLongMin, kLongMax));
      normal.bottom = static_cast<LONG>(std::clamp<LONG64>(restored_top + height, kLongMin, kLongMax));
      saved.length = sizeof(saved);
      saved.flags = 0;
      if (saved.showCmd == SW_SHOWMAXIMIZED) {
        result.initial_show_command = SW_SHOWMAXIMIZED;
        saved.ptMaxPosition = {-1, -1};
        result.maximized_placement = saved;
        // Size the hidden window to the final maximized client area before
        // FlutterViewController creates its swap chain so the first frame
        // renders directly at maximized dimensions.
        RECT max_client = work;
        FitMaximizedClientForMonitor(target_monitor, max_client);
        const LONG max_w = std::max<LONG>(1, max_client.right - max_client.left);
        const LONG max_h = std::max<LONG>(1, max_client.bottom - max_client.top);
        SetWindowPos(window, nullptr, max_client.left, max_client.top,
                     max_w, max_h, SWP_NOZORDER | SWP_NOACTIVATE);
      } else {
        // Get/SetWindowPlacement use workspace coordinates and handle changed monitors.
        // Keep startup hidden until Flutter's first frame is ready.
        saved.showCmd = SW_HIDE;
        SetWindowPlacement(window, &saved);
      }
    }
  }
  return result;
}

DesktopIntegration::DesktopIntegration(HWND window, flutter::BinaryMessenger* messenger,
                                       StartupPlacement startup_placement)
    : window_(window),
      initial_show_command_(startup_placement.initial_show_command),
      initial_maximized_placement_(startup_placement.maximized_placement) {
  async_io_ = std::make_shared<AsyncIoState>();
  async_io_->window = window;
  tray_state_ = std::make_shared<TrayState>();
  tray_state_->window = window;
  UpdateTheme();
  UpdateHitTestMetrics();
  subtitles_ = std::make_unique<SubtitleWindow>(GetModuleHandle(nullptr));
  media_ = std::make_unique<MediaControls>(window);
  scheduled_tasks_ = std::make_unique<ScheduledTasks>(window);
  network_proxy_ = std::make_unique<NetworkProxy>(window, messenger);
  desktop_ = std::make_unique<Channel>(messenger,"doujin_audio/windows_desktop",&flutter::StandardMethodCodec::GetInstance());
  desktop_->SetMethodCallHandler([this](const auto& call, auto result) {
    try {
      if (call.method_name() == "ready") {
        ready_ = true;
        result->Success();
        window_maximized_.reset();
        PublishWindowMaximized();
        desktop_->InvokeMethod("floatingPlayer", std::make_unique<Value>(floating_player_));
        auto pending = std::move(pending_); pending_.clear();
        for (const auto& action : pending) Action(action);
      } else if (call.method_name() == "exit") {
        result->Success();
        if (!ending_session_ && !quitting_) {
          quitting_ = true;
          SavePlacement();
          PostMessage(window_,WM_CLOSE,0,0);
        }
      } else if (call.method_name() == "setCloseToTray") {
        close_to_tray_ = RequiredBool(Arguments(call), "enabled");
        result->Success();
      } else if (call.method_name() == "setLaunchAtStartup") {
        SetLaunchAtStartup(RequiredBool(Arguments(call), "enabled"));
        result->Success();
      } else if (call.method_name() == "getLaunchAtStartup") {
        result->Success(Value(LaunchAtStartup()));
      } else if (call.method_name() == "setTrayLabels") {
        SetTrayLabels(Arguments(call));
        result->Success();
      } else if (call.method_name() == "setTrayState") {
        const auto& args = Arguments(call);
        const auto muted = RequiredBool(args, "muted");
        const auto privacy = RequiredBool(args, "privatePlayback");
        const auto timer = winrt::to_hstring(Required<std::string>(args, "timer"));
        const auto tooltip = winrt::to_hstring(RequiredText(args, "tooltip"));
        muted_ = muted;
        private_playback_ = privacy;
        if (const auto subtitle_flag = Find(args, "subtitleEnabled")) {
          if (const auto enabled = std::get_if<bool>(subtitle_flag)) {
            subtitle_visible_ = *enabled;
          }
        }
        timer_summary_ = timer.c_str();
        SetTrayTooltip(privacy ? L"Doujin Audio" : tooltip.c_str());
        if (privacy) {
          media_->UpdateTimeline(0, 0, false, 0);
        }
        result->Success();
      } else if (call.method_name() == "setTimeline") {
        const auto& args = Arguments(call);
        const auto position = Milliseconds(args, "positionMs");
        const auto duration = Milliseconds(args, "durationMs");
        const bool playing = RequiredBool(args, "playing");
        const auto revision = RequiredDimension(args, "revision", INT_MAX);
        media_->UpdateTimeline(position, private_playback_ ? 0 : duration, playing, revision);
        result->Success();
      } else if (call.method_name() == "setFullscreen") {
        SetFullscreen(RequiredBool(Arguments(call),"enabled")); result->Success();
      } else if (call.method_name() == "setFloatingPlayer") {
        const auto& args = Arguments(call);
        const bool enabled = RequiredBool(args, "enabled");
        if (enabled) {
          const FloatingGeometry geometry{
              RequiredDimension(args, "width"), RequiredDimension(args, "collapsedHeight"),
              RequiredDimension(args, "expandedHeight"), RequiredDimension(args, "maxHeight"),
              RequiredDimension(args, "expandedRadius")};
          if (geometry.collapsed_height > geometry.width ||
              geometry.collapsed_height >= geometry.expanded_height ||
              geometry.expanded_height > geometry.max_height ||
              2 * geometry.expanded_radius > std::min(geometry.width, geometry.expanded_height))
            throw std::invalid_argument("floating geometry");
          if (!floating_player_) floating_geometry_ = geometry;
        }
        SetFloatingPlayer(enabled);
        result->Success();
      } else if (call.method_name() == "setFloatingPlayerHeight") {
        const int height = RequiredDimension(Arguments(call), "height");
        if (floating_player_ && (height < floating_geometry_.collapsed_height ||
                                 height > floating_geometry_.max_height))
          throw std::invalid_argument("height");
        if (floating_player_ && height != floating_height_) ResizeFloatingPlayer(height, false);
        result->Success();
      } else if (call.method_name() == "setCaptionVisible") {
        caption_visible_ = RequiredBool(Arguments(call), "visible");
        last_hit_valid_ = false;
        if (!caption_visible_) CancelCaptionPress();
        result->Success();
      } else if (call.method_name() == "windowCommand") {
        RunWindowCommand(RequiredText(Arguments(call), "command"));
        result->Success();
      } else if (call.method_name() == "headphoneOutput" ||
                 call.method_name() == "listAudioOutputs") {
        auto request = std::make_shared<AsyncIoState::Request>();
        request->op = call.method_name() == "listAudioOutputs"
            ? AsyncIoState::Op::kListAudioOutputs
            : AsyncIoState::Op::kHeadphoneOutput;
        request->result = std::move(result);
        AsyncIoState::Submit(async_io_, std::move(request));
      } else if (call.method_name() == "createImageThumbnail") {
        const auto& args = Arguments(call);
        const auto source = RequiredText(args, "source");
        const auto destination = RequiredText(args, "destination");
        const auto max_edge = RequiredDimension(args, "maxEdge", 4096);
        const int quality = Find(args, "quality") ? RequiredDimension(args, "quality", 100) : 88;
        auto request = std::make_shared<AsyncIoState::Request>();
        request->op = AsyncIoState::Op::kCreateImageThumbnail;
        request->path = std::filesystem::path(winrt::to_hstring(source).c_str());
        request->dest_path =
            std::filesystem::path(winrt::to_hstring(destination).c_str());
        request->max_edge = max_edge;
        request->quality = quality;
        request->result = std::move(result);
        AsyncIoState::Submit(async_io_, std::move(request));
      } else if (call.method_name() == "getHotkeyStatus") {
        result->Success(Value(media_->HotkeyStatus()));
      } else { result->NotImplemented(); }
    } catch (const std::invalid_argument& e) { result->Error("invalid_argument",e.what()); }
      catch (const winrt::hresult_error& e) { result->Error("desktop_error",winrt::to_string(e.message())); }
      catch (const std::exception& e) { result->Error("desktop_error",e.what()); }
  });
  auto add = [&](const char* name, auto handler) -> Channel* {
    auto channel = std::make_unique<Channel>(messenger,name,&flutter::StandardMethodCodec::GetInstance());
    auto* raw = channel.get();
    channel->SetMethodCallHandler([handler](const auto& call, auto result) {
      try { handler(call, result); }
      catch (const std::invalid_argument& e) { Failure(*result, "invalid_argument", e.what()); }
      catch (const winrt::hresult_error& e) { Failure(*result, "platform_error", winrt::to_string(e.message())); }
      catch (const std::exception& e) { Failure(*result, "platform_error", e.what()); }
    });
    channels_.push_back(std::move(channel));
    return raw;
  };
  auto* subtitle_channel = add("doujin_audio/subtitle_overlay",[this](const auto& call, auto& reply) {
    auto& result = *reply;
    const auto& name = call.method_name(); const auto& args = Arguments(call);
    if (name == "canDrawOverlays") Success(result,Value(true));
    else if (name == "startOverlay") {
      const bool shown = subtitles_->Show(true);
      if (shown) subtitle_visible_ = true;
      Success(result, Value(shown));
    } else if (name == "stopOverlay") {
      subtitles_->Show(false);
      subtitle_visible_ = false;
      Success(result);
    }
    else if (name == "getWindowWidth") Success(result,Value(subtitles_->CurrentLogicalWidth()));
    else if (name == "updateSubtitle") {
      const auto& entries = Required<flutter::EncodableList>(args, "entries");
      std::vector<SubtitleWindow::Entry> content;
      content.reserve(entries.size());
      for (const auto& entry : entries) {
        const auto data = std::get_if<Map>(&entry);
        if (!data) throw std::invalid_argument("entry");
        const auto& text = Required<std::string>(*data, "text");
        content.push_back({
            std::wstring(winrt::to_hstring(text)),
            Find(*data, "source")
                ? std::wstring(winrt::to_hstring(RequiredText(*data, "source")))
                : std::wstring{},
        });
      }
      subtitles_->Update(std::move(content));
      Success(result);
    } else if (name == "updateStyle") { subtitles_->Style(args); Success(result); }
    else result.NotImplemented();
  });
  subtitles_->SetWidthChangedCallback([this, subtitle_channel](double width) {
    if (ready_ && !quitting_ && !ending_session_ && subtitle_channel) {
      subtitle_channel->InvokeMethod(
          "windowWidthChanged", std::make_unique<Value>(width));
    }
  });
  add("doujin_audio/notifications",[this](const auto& call, auto& reply) {
    auto& result = *reply;
    const auto& name = call.method_name();
    if (name == "syncUnifiedPlaybackNotifications") {
      media_->Update(Arguments(call));
    } else if (name == "clearUnifiedPlaybackNotifications") {
      media_->Clear();
    } else {
      result.NotImplemented();
      return;
    }
    RefreshPower();
    Success(result);
  });
  add("doujin_audio/app_lifecycle",[this](const auto& call, auto& reply) {
    auto& result = *reply;
    if (call.method_name() == "terminateForPendingRestore") {
      Success(result); Action("exit");
    } else if (call.method_name() == "syncAppTheme") {
      const auto& args = Arguments(call);
      auto mode = RequiredText(args,"themeMode");
      if (mode != "system" && mode != "dark" && mode != "light") throw std::invalid_argument("themeMode");
      const auto read_optional_rgb = [&args](const char* key) -> std::optional<COLORREF> {
        const auto value = Find(args, key);
        if (!value || std::holds_alternative<std::monostate>(*value)) return std::nullopt;
        const auto color = std::get_if<int32_t>(value);
        if (!color || *color < 0 || *color > 0xffffff) throw std::invalid_argument(key);
        return RGB((*color >> 16) & 0xff, (*color >> 8) & 0xff, *color & 0xff);
      };
      if (Find(args, "lightWindowBorderColor") || Find(args, "darkWindowBorderColor")) {
        light_window_border_color_ = read_optional_rgb("lightWindowBorderColor");
        dark_window_border_color_ = read_optional_rgb("darkWindowBorderColor");
      }
      theme_mode_ = mode;
      UpdateTheme(); Success(result);
    } else if (call.method_name() == "getSystemAccentColor") {
      DWORD color = 0;
      BOOL opaque = FALSE;
      if (SUCCEEDED(DwmGetColorizationColor(&color, &opaque))) {
        const int64_t argb = static_cast<int64_t>(0xff000000u | (color & 0x00ffffffu));
        Success(result, Value(argb));
      } else {
        Success(result);
      }
    } else if (call.method_name() == "syncTrayMenu") {
      const auto& args = Arguments(call);
      const auto label = [&args](const char* key) {
        return std::wstring(winrt::to_hstring(RequiredText(args, key)));
      };
      SetTrayLabels(args);
      const auto play = label("play");
      const auto pause = label("pause");
      tray_labels_ = {label("open"), label("toggle"), label("previous"), label("next"), label("exit")};
      media_->SetThumbnailLabels({tray_labels_[2], play, pause, tray_labels_[3]});
      Success(result);
    } else result.NotImplemented();
  });
  add("doujin_audio/update", [this](const auto& call, auto& result) {
    const auto& name = call.method_name();
    const auto& args = Arguments(call);
    if (name == "getAppVersion") {
      std::string version_name(FLUTTER_VERSION);
      const auto plus = version_name.find('+');
      if (plus != std::string::npos) version_name.erase(plus);
      Success(*result,Value(Map{{Value("versionName"),Value(version_name)},
        {Value("buildNumber"),Value(FLUTTER_VERSION_BUILD)}, {Value("platform"),Value("windows")}}));
    } else if (name == "openReleasePage") {
      OpenReleasePage(args, result);
    } else if (name == "installWindowsUpdate") {
      InstallWindowsUpdate(args, result);
      // The installer asks the running app to exit only when the user commits installation.
    } else {
      result->NotImplemented();
    }
  });
  add("doujin_audio/power", [this](const auto& call, auto& result) {
    const auto& name = call.method_name(); const auto& args = Arguments(call);
    if (name == "syncPlaybackTimerAlarms") {
      scheduled_tasks_->Sync(args, result);
    }
    else if (name == "setKeepScreenOn") {
      screen_on_ = RequiredBool(args,"enabled");
      RefreshPower(); Success(*result,Value(true));
    } else result->NotImplemented();
  });
  add("doujin_audio/file_cache", [this](const auto& call, auto& result) {
    if (call.method_name() == "openContainingFolder") {
      OpenContainingFolder(Arguments(call),result);
      return;
    }
    if (call.method_name() == "getStorageUsage") {
      GetStorageUsage(Arguments(call), result);
      return;
    }
    result->NotImplemented();
  });
}
DesktopIntegration::~DesktopIntegration() {
  if (desktop_) desktop_->SetMethodCallHandler(nullptr);
  for (const auto& channel : channels_) {
    if (channel) channel->SetMethodCallHandler(nullptr);
  }
  *alive_ = false;
  CloseNativeMenu(native_menu_open_);
  if (content_) RemoveWindowSubclass(content_, ContentProc, 0);
  std::vector<std::shared_ptr<AsyncIoState::Request>> pending;
  {
    std::lock_guard<std::mutex> lock(async_io_->mutex);
    async_io_->window = nullptr;
    async_io_->queued.clear();
    pending.swap(async_io_->pending);
  }
  // Shell/filesystem calls cannot be cancelled reliably. Complete replies on
  // the platform thread without waiting for those workers during engine teardown.
  for (const auto& request : pending) {
    Failure(*request->result, "platform_error",
            "Window closed before desktop operation completed");
    request->result.reset();
  }
  scheduled_tasks_.reset();
  RemoveTray(true);
  SetThreadExecutionState(ES_CONTINUOUS);
}
void DesktopIntegration::OpenContainingFolder(const Map& args,
    std::unique_ptr<Result>& result) {
  const auto target = RequiredText(args,"path");
  if (target.find('\0') != std::string::npos) throw std::invalid_argument("path");
  std::filesystem::path path(winrt::to_hstring(target).c_str());
  if (!path.is_absolute()) throw std::invalid_argument("path");
  const auto request = std::make_shared<AsyncIoState::Request>();
  request->op = AsyncIoState::Op::kOpenFolder;
  request->result = std::move(result);
  request->path = std::move(path);
  AsyncIoState::Submit(async_io_, std::move(request));
}
void DesktopIntegration::GetStorageUsage(const Map& args, std::unique_ptr<Result>& result) {
  const auto request = std::make_shared<AsyncIoState::Request>();
  request->op = AsyncIoState::Op::kGetStorageUsage;
  if (Find(args, "drive")) {
    const auto drive = RequiredText(args, "drive");
    if (drive.size() != 3 || drive[0] < 'A' || drive[0] > 'Z' ||
        drive[1] != ':' || drive[2] != '\\') {
      throw std::invalid_argument("drive");
    }
    request->path = std::filesystem::path(winrt::to_hstring(drive).c_str());
  }
  request->result = std::move(result);
  AsyncIoState::Submit(async_io_, std::move(request));
}
void DesktopIntegration::OpenReleasePage(const Map& args,
    std::unique_ptr<Result>& result) {
  const auto url = RequiredText(args,"url");
  if (url.find('\0') != std::string::npos ||
      (url.rfind("https://",0) != 0 && url.rfind("http://",0) != 0 && url.rfind("mailto:",0) != 0)) {
    throw std::invalid_argument("url");
  }
  const auto request = std::make_shared<AsyncIoState::Request>();
  request->op = AsyncIoState::Op::kOpenReleasePage;
  request->result = std::move(result);
  request->target = std::wstring(winrt::to_hstring(url));
  AsyncIoState::Submit(async_io_, std::move(request));
}
void DesktopIntegration::InstallWindowsUpdate(const Map& args,
    std::unique_ptr<Result>& result) {
  const auto raw_path = RequiredText(args,"path");
  if (raw_path.find('\0') != std::string::npos) throw std::invalid_argument("path");
  std::filesystem::path path(winrt::to_hstring(raw_path).c_str());
  if (!path.is_absolute() || _wcsicmp(path.extension().c_str(), L".exe") != 0) {
    throw std::invalid_argument("path");
  }
  const auto request = std::make_shared<AsyncIoState::Request>();
  request->op = AsyncIoState::Op::kInstallUpdate;
  request->result = std::move(result);
  request->path = std::move(path);
  AsyncIoState::Submit(async_io_, std::move(request));
}
void DesktopIntegration::ReplyAsyncIo() {
  std::vector<std::shared_ptr<AsyncIoState::Request>> replies;
  {
    std::lock_guard<std::mutex> lock(async_io_->mutex);
    async_io_->replies.BeginDrainLocked();
    auto& pending = async_io_->pending;
    for (auto it = pending.begin(); it != pending.end();) {
      if ((*it)->completed) { replies.push_back(*it); it = pending.erase(it); }
      else ++it;
    }
  }
  for (const auto& reply : replies) {
    if (reply->error.empty()) Success(*reply->result,reply->value);
    else Failure(*reply->result, reply->error_code, reply->error);
    reply->result.reset();
  }
}
void DesktopIntegration::CompleteDeferredInit() {
  if (deferred_init_done_) return;
  deferred_init_done_ = true;
  AddTray();
  if (!deferred_media_init_done_ &&
      !PostMessage(window_, kDeferredMediaInit, 0, 0)) {
    CompleteDeferredMediaInit();
  }
}
void DesktopIntegration::CompleteDeferredMediaInit() {
  if (deferred_media_init_done_ || quitting_ || ending_session_) return;
  deferred_media_init_done_ = true;
  if (media_) media_->Initialize();
}
void DesktopIntegration::AddTray(bool explorer_restarted) {
  if (quitting_ || ending_session_ || !tray_state_) return;
  const UINT dpi = SafeWindowDpi(window_);
  bool fallback_sync = false;
  {
    std::lock_guard<std::mutex> lock(tray_state_->mutex);
    if (tray_state_->removed) return;
    if (explorer_restarted) tray_state_->added = false;
    else if (tray_state_->icon_dpi == dpi &&
             (tray_state_->added || tray_state_->worker_running)) return;
    tray_state_->icon_dpi = dpi;
    tray_state_->pending = true;
    if (tray_state_->worker_running) return;
    auto owner = std::make_unique<std::shared_ptr<TrayState>>(tray_state_);
    if (TrySubmitThreadpoolCallback(TrayState::AddWorker, owner.get(), nullptr)) {
      owner.release();
      tray_state_->worker_running = true;
      return;
    }
    fallback_sync = true;
  }
  if (fallback_sync) {
    // Only reached if threadpool submission itself fails.
    tray_state_->RunAdd();
  }
}
void DesktopIntegration::RemoveTray(bool wait_for_completion) {
  if (!tray_state_) return;
  bool should_delete = false;
  HWND target = nullptr;
  {
    std::lock_guard<std::mutex> lock(tray_state_->mutex);
    tray_state_->removed = true;
    tray_state_->pending = false;
    target = tray_state_->window;
    if (tray_state_->added) {
      tray_state_->added = false;
      should_delete = true;
    }
  }
  if (should_delete && target) {
    if (!wait_for_completion) {
      auto owner = std::make_unique<HWND>(target);
      if (TrySubmitThreadpoolCallback(TrayState::RemoveWorker, owner.get(), nullptr)) {
        owner.release();
        return;
      }
    }
    NOTIFYICONDATAW icon{};
    icon.cbSize = sizeof(icon);
    icon.hWnd = target;
    icon.uID = 1;
    Shell_NotifyIconW(NIM_DELETE, &icon);
  }
}
void DesktopIntegration::Action(const std::string& action) {
  if (ending_session_) return;
  if (!ready_) {
    if (action == "exit") {
      if (!quitting_) {
        quitting_ = true;
        SavePlacement();
        PostMessage(window_, WM_CLOSE, 0, 0);
      }
      return;
    }
    pending_.push_back(action);
    return;
  }
  desktop_->InvokeMethod("action",std::make_unique<Value>(action));
}
void DesktopIntegration::EndSession() {
  if (ending_session_) return;
  ending_session_ = true;
  CloseNativeMenu(native_menu_open_);
  if (!quitting_) SavePlacement();
  if (subtitles_) subtitles_->SavePlacement();
  struct Completion { bool finished = false; bool success = false; };
  // A reply may arrive after the deadline, so it must not capture stack state.
  const auto completion = std::make_shared<Completion>();
  const auto deadline = GetTickCount64() + 4000;
  bool sent = false;
  while (!completion->finished && GetTickCount64() < deadline) {
    if (ready_ && !sent) {
      sent = true;
      desktop_->InvokeMethod("action",std::make_unique<Value>("endSession"),
        std::make_unique<flutter::MethodResultFunctions<Value>>(
          [completion](const Value*) { completion->finished = true; completion->success = true; },
          [completion](const std::string&, const std::string&, const Value*) { completion->finished = true; },
          [completion]() { completion->finished = true; }));
    }
    if (completion->finished) break;
    // Flutter runs channel replies on the window thread; keep its messages moving.
    MSG message;
    while (PeekMessage(&message,nullptr,0,0,PM_REMOVE)) {
      if (message.message == WM_QUIT) {
        PostQuitMessage(static_cast<int>(message.wParam));
        completion->finished = true;
        break;
      }
      TranslateMessage(&message);
      DispatchMessage(&message);
      if (completion->finished || GetTickCount64() >= deadline) break;
    }
    const auto now = GetTickCount64();
    if (ready_ && !sent) continue;
    if (!completion->finished && now < deadline) {
      MsgWaitForMultipleObjectsEx(0,nullptr,static_cast<DWORD>(deadline-now),
        QS_ALLINPUT,MWMO_INPUTAVAILABLE);
    }
  }
  CloseNativeMenu(native_menu_open_);
  if (subtitles_) subtitles_->SavePlacement();
  RemoveTray(true);
  SetThreadExecutionState(ES_CONTINUOUS);
  power_flags_ = ES_CONTINUOUS;
  const char* status = !completion->finished ? "DoujinAudio: endSession timed out after 4 seconds\n"
    : completion->success ? "DoujinAudio: endSession completed\n" : "DoujinAudio: endSession failed\n";
  OutputDebugStringA(status);
  std::cerr << status;
}
bool DesktopIntegration::UsesDarkTheme() const {
  if (theme_mode_ != "system") return theme_mode_ == "dark";
  DWORD value = 1, size = sizeof(value);
  RegGetValueW(HKEY_CURRENT_USER,L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize",L"AppsUseLightTheme",RRF_RT_REG_DWORD,nullptr,&value,&size);
  return value == 0;
}
void DesktopIntegration::UpdateTheme() {
  // Retain DWM shadows behind Flutter. The floating capsule has its own region.
  const bool main_window = !fullscreen_ && !floating_player_;
  const MARGINS margins{0, 0, main_window ? 1 : 0, 0};
  DwmExtendFrameIntoClientArea(window_, &margins);
  const auto corners = main_window ? DWMWCP_ROUND : DWMWCP_DONOTROUND;
  DwmSetWindowAttribute(window_, DWMWA_WINDOW_CORNER_PREFERENCE, &corners, sizeof(corners));
  const BOOL dark = UsesDarkTheme() ? TRUE : FALSE;
  if (applied_dark_mode_ != dark) {
    constexpr DWORD kDwmwaUseImmersiveDarkMode = 20;
    constexpr DWORD kDwmwaUseImmersiveDarkModeBefore20H1 = 19;
    if (FAILED(DwmSetWindowAttribute(
            window_, kDwmwaUseImmersiveDarkMode, &dark, sizeof(dark)))) {
      DwmSetWindowAttribute(
          window_, kDwmwaUseImmersiveDarkModeBefore20H1, &dark, sizeof(dark));
    }
    applied_dark_mode_ = dark;
  }
  HIGHCONTRASTW contrast{sizeof(contrast)};
  SystemParametersInfoW(SPI_GETHIGHCONTRAST, sizeof(contrast), &contrast, 0);
  const bool high_contrast = (contrast.dwFlags & HCF_HIGHCONTRASTON) != 0;
  constexpr DWORD kDwmwaBorderColor = 34;
  constexpr COLORREF kDwmwaColorDefault = 0xFFFFFFFF;
  constexpr COLORREF kDwmwaColorNone = 0xFFFFFFFE;
  const auto& preferred = dark ? dark_window_border_color_ : light_window_border_color_;
  const COLORREF border_color = fullscreen_ || floating_player_
      ? kDwmwaColorNone
      : high_contrast ? kDwmwaColorDefault : preferred.value_or(kDwmwaColorDefault);
  if (applied_border_color_ != border_color) {
    DwmSetWindowAttribute(window_, kDwmwaBorderColor, &border_color, sizeof(border_color));
    applied_border_color_ = border_color;
  }
}

void DesktopIntegration::SetTrayTooltip(std::wstring text) {
  if (text.size() > 127) {
    text.resize(126);
    if (IS_HIGH_SURROGATE(text.back())) text.pop_back();
    text.push_back(L'\u2026');
  }
  {
    std::lock_guard<std::mutex> lock(tray_state_->mutex);
    if (tray_state_->tooltip == text) return;
    tray_state_->tooltip = std::move(text);
    // Reuse the serialized shell worker even during Explorer registration.
    tray_state_->icon_dpi = 0;
  }
  if (deferred_init_done_) AddTray();
}

void DesktopIntegration::SetTrayLabels(const Map& args) {
  constexpr const char* keys[] = {"mute", "toggleSubtitle", "toggleMiniPlayer",
                                  "togglePrivatePlayback", "cancelTimer"};
  for (size_t i = 0; i < extra_labels_.size(); ++i) {
    if (Find(args, keys[i])) {
      extra_labels_[i] = winrt::to_hstring(RequiredText(args, keys[i])).c_str();
    }
  }
}

void DesktopIntegration::ShowTrayMenu() {
  if (native_menu_open_ || ending_session_ || quitting_) return;
  const HMENU menu = CreatePopupMenu();
  if (!menu) return;

  const bool enabled[] = {true, media_->CanToggle(), media_->CanSkipPrevious(),
                          media_->CanSkipNext(), true};
  for (size_t index = 0; index < tray_labels_.size(); ++index) {
    if (index + 1 == tray_labels_.size()) {
      AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
      const bool checked[] = {muted_, subtitle_visible_,
                                floating_player_, private_playback_};
      const bool item_enabled[] = {
          media_->CanToggle(),
          subtitle_visible_ || media_->CanToggle(),
          true,
          true,
      };
      for (size_t i = 0; i < std::size(checked); ++i) {
        const UINT flags = MF_STRING | (checked[i] ? MF_CHECKED : MF_UNCHECKED) |
            (item_enabled[i] ? MF_ENABLED : MF_GRAYED);
        AppendMenuW(menu, flags, 6 + i, extra_labels_[i].c_str());
      }
      if (!timer_summary_.empty()) {
        const auto timer = extra_labels_[4] + L" (" + timer_summary_ + L")";
        AppendMenuW(menu, MF_STRING, 10, timer.c_str());
      }
      AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
    }
    AppendMenuW(menu, MF_STRING | (enabled[index] ? MF_ENABLED : MF_GRAYED),
                index + 1, tray_labels_[index].c_str());
  }

  POINT point{};
  GetCursorPos(&point);
  const auto alive = alive_;
  native_menu_open_ = true;
  SetForegroundWindow(window_);
  int command;
  {
    const ScopedTrayMenuTheme theme(UsesDarkTheme());
    command = TrackPopupMenu(menu, TPM_RETURNCMD | TPM_RIGHTBUTTON,
                             point.x, point.y, 0, window_, nullptr);
  }
  DestroyMenu(menu);
  if (!*alive) return;
  native_menu_open_ = false;
  PostMessage(window_, WM_NULL, 0, 0);
  switch (command) {
    case 1: Show(); break;
    case 2: if (media_->CanToggle()) Action("toggle"); break;
    case 3: if (media_->CanSkipPrevious()) Action("previous"); break;
    case 4: if (media_->CanSkipNext()) Action("next"); break;
    case 5: Action("exit"); break;
    case 6: Action("toggleMute"); break;
    case 7: Action("toggleSubtitle"); break;
    case 8:
      if (!IsWindowVisible(window_)) Show();
      Action("toggleMiniPlayer");
      break;
    case 9: Action("togglePrivatePlayback"); break;
    case 10: Action("cancelTimer"); break;
  }
}

void DesktopIntegration::ShowSystemMenu(POINT point) {
  if (!caption_visible_ || fullscreen_ || floating_player_ ||
      native_menu_open_ || quitting_ || ending_session_) return;
  const HMENU menu = GetSystemMenu(window_, FALSE);
  if (!menu) return;
  const bool maximized = IsZoomed(window_) != FALSE;
  for (const auto command : {SC_MOVE, SC_SIZE, SC_MAXIMIZE, SC_RESTORE}) {
    const bool enabled = (command == SC_RESTORE) == maximized;
    EnableMenuItem(menu, command, MF_BYCOMMAND | (enabled ? MF_ENABLED : MF_GRAYED));
  }
  const auto alive = alive_;
  native_menu_open_ = true;
  int selected;
  {
    const ScopedTrayMenuTheme theme(UsesDarkTheme());
    selected = TrackPopupMenu(menu, TPM_RETURNCMD | TPM_RIGHTBUTTON,
                              point.x, point.y, 0, window_, nullptr);
  }
  if (!*alive) return;
  native_menu_open_ = false;
  if (selected && !ending_session_ && !quitting_) {
    PostMessage(window_, WM_SYSCOMMAND, selected, MAKELPARAM(point.x, point.y));
  }
}

void DesktopIntegration::Show() {
  if (quitting_ || ending_session_) return;
  if (!first_frame_ready_) {
    Activate(true);
    return;
  }
  hide_when_tray_ready_ = false;
  if (floating_player_) SetFloatingPlayer(false);
  else if (!initial_shown_) ShowInitial();
  else ShowWindow(window_, IsIconic(window_) ? SW_RESTORE : SW_SHOW);
  SetForegroundWindow(window_); Action("resume");
}
void DesktopIntegration::ShowInitial() {
  initial_shown_ = true;
  if (initial_maximized_placement_) {
    WINDOWPLACEMENT placement = *initial_maximized_placement_;
    initial_maximized_placement_.reset();
    placement.showCmd = SW_SHOWMAXIMIZED;
    SetWindowPlacement(window_, &placement);
    return;
  }
  ShowWindow(window_, initial_show_command_);
}
void DesktopIntegration::OnFirstFrame(bool show_initially) {
  if (first_frame_ready_) return;
  first_frame_ready_ = true;
  const bool show = show_initially || (pending_activate_ && pending_activate_show_);
  const bool activate = pending_activate_;
  pending_activate_ = false;
  pending_activate_show_ = false;
  if (show) {
    ShowInitial();
    if (activate) SetForegroundWindow(window_);
  }
  if (activate) Action("resume");
  if (!deferred_init_done_ && !PostMessage(window_, kDeferredInit, 0, 0)) {
    CompleteDeferredInit();
  }
}
void DesktopIntegration::Activate(bool show_window) {
  if (quitting_ || ending_session_) return;
  if (!first_frame_ready_) {
    pending_activate_ = true;
    if (show_window) pending_activate_show_ = true;
    return;
  }
  if (show_window) Show();
  else Action("resume");
}
void DesktopIntegration::AttachContent(HWND content) {
  content_ = content;
  if (!SetWindowSubclass(content_, ContentProc, 0, reinterpret_cast<DWORD_PTR>(this))) {
    winrt::throw_last_error();
  }
  UpdateHitTestMetrics();
}

bool DesktopIntegration::LayoutFloatingContent() {
  if (!floating_player_ || !content_) return false;

  RECT client{};
  GetClientRect(window_, &client);
  if (client.right <= 0 || client.bottom <= 0) return true;

  // Keep the Flutter surface at least at expanded height while letting
  // menu-expanded windows grow smoothly without clipping the popup overlay.
  const int height = std::max<int>(
      client.bottom, MulDiv(floating_geometry_.expanded_height, SafeWindowDpi(window_), 96));
  RECT content_client{};
  GetClientRect(content_, &content_client);
  if (content_client.right != client.right || content_client.bottom != height) {
    SetWindowPos(
        content_,
        nullptr,
        0,
        0,
        client.right,
        height,
        SWP_NOZORDER | SWP_NOACTIVATE | SWP_NOCOPYBITS | SWP_NOREDRAW);
  }
  return true;
}

void DesktopIntegration::UpdateHitTestBounds() {
  if (!hit_test_metrics_valid_) {
    UpdateHitTestMetrics();
    return;
  }
  RECT client{};
  if (!GetClientRect(window_, &client)) {
    hit_test_metrics_valid_ = false;
    last_hit_valid_ = false;
    return;
  }
  MapWindowPoints(window_, nullptr, reinterpret_cast<POINT*>(&client), 2);
  client_screen_rect_ = client;
  window_zoomed_ = IsZoomed(window_) != FALSE;
  last_hit_valid_ = false;
}
void DesktopIntegration::UpdateHitTestMetrics() {
  RECT client{};
  if (!GetClientRect(window_, &client)) {
    hit_test_metrics_valid_ = false;
    last_hit_valid_ = false;
    return;
  }
  MapWindowPoints(window_, nullptr, reinterpret_cast<POINT*>(&client), 2);
  const UINT dpi = SafeWindowDpi(window_);
  const int padding = GetSystemMetricsForDpi(SM_CXPADDEDBORDER, dpi);
  client_screen_rect_ = client;
  resize_border_y_ = GetSystemMetricsForDpi(SM_CYFRAME, dpi) + padding;
  resize_border_x_ = GetSystemMetricsForDpi(SM_CXFRAME, dpi) + padding;
  caption_buttons_width_ = MulDiv(138, dpi, 96);
  caption_height_ = MulDiv(32, dpi, 96);
  maximize_left_inset_ = MulDiv(92, dpi, 96);
  maximize_right_inset_ = MulDiv(46, dpi, 96);
  caption_resize_border_y_ =
      std::min(resize_border_y_, std::max(2, MulDiv(4, dpi, 96)));
  window_zoomed_ = IsZoomed(window_) != FALSE;
  hit_test_metrics_valid_ = true;
  last_hit_valid_ = false;
}
LRESULT DesktopIntegration::CaptionHit(POINT screen) const {
  if (fullscreen_ || floating_player_ || !hit_test_metrics_valid_) {
    return HTNOWHERE;
  }
  if (last_hit_valid_ && last_hit_point_.x == screen.x &&
      last_hit_point_.y == screen.y) {
    return last_hit_result_;
  }
  LRESULT hit = HTNOWHERE;
  if (screen.x >= client_screen_rect_.left &&
      screen.x < client_screen_rect_.right &&
      screen.y >= client_screen_rect_.top &&
      screen.y < client_screen_rect_.bottom) {
    if (!window_zoomed_) {
      const bool left = screen.x < client_screen_rect_.left + resize_border_x_;
      const bool right = screen.x >= client_screen_rect_.right - resize_border_x_;
      const bool over_caption_buttons = caption_visible_ && !right &&
          screen.x >= client_screen_rect_.right - caption_buttons_width_;
      const int effective_top_border =
          over_caption_buttons ? caption_resize_border_y_ : resize_border_y_;
      const bool top = screen.y < client_screen_rect_.top + effective_top_border;
      const bool bottom = screen.y >= client_screen_rect_.bottom - resize_border_y_;
      if (top || bottom || left || right) {
        if (top && left) hit = HTTOPLEFT;
        else if (top && right) hit = HTTOPRIGHT;
        else if (bottom && left) hit = HTBOTTOMLEFT;
        else if (bottom && right) hit = HTBOTTOMRIGHT;
        else if (top) hit = HTTOP;
        else if (bottom) hit = HTBOTTOM;
        else if (left) hit = HTLEFT;
        else hit = HTRIGHT;
      }
    }
    if (hit == HTNOWHERE && caption_visible_ && SupportsSnapLayouts() &&
        screen.y < client_screen_rect_.top + caption_height_ &&
        screen.x >= client_screen_rect_.right - maximize_left_inset_ &&
        screen.x < client_screen_rect_.right - maximize_right_inset_) {
      hit = HTMAXBUTTON;
    }
  }
  last_hit_point_ = screen;
  last_hit_result_ = hit;
  last_hit_valid_ = true;
  return hit;
}
LRESULT CALLBACK DesktopIntegration::ContentProc(HWND content, UINT message, WPARAM wp,
                                                 LPARAM lp, UINT_PTR, DWORD_PTR data) {
  if (message == WM_ERASEBKGND) return 1;
  // Windows needs the top-level hit for resizing and the Snap Layout flyout.
  if (message == WM_NCHITTEST &&
      reinterpret_cast<const DesktopIntegration*>(data)->CaptionHit(
          {GET_X_LPARAM(lp), GET_Y_LPARAM(lp)}) != HTNOWHERE) {
    return HTTRANSPARENT;
  }
  return DefSubclassProc(content, message, wp, lp);
}
void DesktopIntegration::RefreshPower() {
  const auto flags = ES_CONTINUOUS | (media_->IsPlaying() ? ES_SYSTEM_REQUIRED : 0) |
                     (screen_on_ ? ES_DISPLAY_REQUIRED : 0);
  if (power_flags_ == flags) return;
  if (SetThreadExecutionState(flags) == 0) winrt::throw_last_error();
  power_flags_ = flags;
}
void DesktopIntegration::SavePlacement() {
  if (fullscreen_ || floating_player_ || !IsWindowVisible(window_) || IsIconic(window_)) return;
  WINDOWPLACEMENT placement{sizeof(WINDOWPLACEMENT)};
  if (!GetWindowPlacement(window_,&placement)) return;
  HKEY key;
  if (RegCreateKeyExW(HKEY_CURRENT_USER,kSettingsKey,0,nullptr,0,KEY_SET_VALUE,nullptr,&key,nullptr) == ERROR_SUCCESS) {
    RegSetValueExW(key,L"WindowPlacement",0,REG_BINARY,reinterpret_cast<const BYTE*>(&placement),sizeof(placement));
    const DWORD dpi = SafeWindowDpi(window_);
    RegSetValueExW(key,L"WindowDpi",0,REG_DWORD,reinterpret_cast<const BYTE*>(&dpi),sizeof(dpi));
    RegCloseKey(key);
  }
}
void DesktopIntegration::SetFullscreen(bool enabled) {
  if (floating_player_ || fullscreen_ == enabled) return;
  CancelCaptionPress();
  const LONG_PTR visible = GetWindowLongPtr(window_, GWL_STYLE) & WS_VISIBLE;
  const UINT hidden_flags = visible ? 0 : (SWP_NOZORDER | SWP_NOACTIVATE);
  if (enabled) {
    MONITORINFO monitor{sizeof(MONITORINFO)};
    const HMONITOR target_monitor =
        MonitorFromWindow(window_, MONITOR_DEFAULTTONEAREST);
    if (!target_monitor || !GetMonitorInfo(target_monitor, &monitor) ||
        monitor.rcMonitor.right <= monitor.rcMonitor.left ||
        monitor.rcMonitor.bottom <= monitor.rcMonitor.top) {
      return;
    }
    WINDOWPLACEMENT placement{sizeof(WINDOWPLACEMENT)};
    if (!GetWindowPlacement(window_, &placement)) {
      return;
    }
    placement_ = placement;
    fullscreen_ = true;
    UpdateTheme();
    SetWindowLongPtr(window_, GWL_STYLE, kFramelessWindowStyle | visible);
    SetWindowPos(window_, visible ? HWND_TOP : nullptr,
      monitor.rcMonitor.left, monitor.rcMonitor.top,
      monitor.rcMonitor.right - monitor.rcMonitor.left,
      monitor.rcMonitor.bottom - monitor.rcMonitor.top,
      SWP_FRAMECHANGED | hidden_flags);
  } else {
    fullscreen_ = false;
    SetWindowLongPtr(window_, GWL_STYLE, Win32Window::kMainWindowStyle | visible);
    WINDOWPLACEMENT placement = placement_;
    if (!visible) placement.showCmd = SW_HIDE;
    SetWindowPlacement(window_, &placement);
    SetWindowPos(window_, nullptr, 0, 0, 0, 0,
      SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_FRAMECHANGED | (visible ? 0 : SWP_NOACTIVATE));
    UpdateTheme();
  }
  UpdateHitTestMetrics();
}

void DesktopIntegration::ResizeFloatingPlayer(int logical_height, bool entering,
                                              const RECT* dpi_suggested,
                                              UINT override_dpi) {
  RECT rect{};
  if (!GetWindowRect(window_, &rect)) winrt::throw_last_error();
  MONITORINFO monitor{sizeof(MONITORINFO)};
  const HMONITOR target_monitor = dpi_suggested
      ? MonitorFromRect(dpi_suggested, MONITOR_DEFAULTTONEAREST)
      : MonitorFromWindow(window_, MONITOR_DEFAULTTONEAREST);
  if (!GetMonitorInfoW(target_monitor, &monitor))
    winrt::throw_last_error();
  const auto dpi = override_dpi > 0 ? override_dpi : SafeWindowDpi(window_);
  const int height = MulDiv(logical_height, dpi, 96);
  const auto& geometry = floating_geometry_;
  const int width = MulDiv(geometry.width, dpi, 96);
  const int expanded = MulDiv(
      std::max(geometry.expanded_height, logical_height), dpi, 96);
  const int margin = MulDiv(16, dpi, 96);
  const RECT& work = monitor.rcWork;
  LONG x;
  LONG y;
  if (dpi_suggested && floating_moving_) {
    // Keep Windows' suggested origin during cross-DPI drags to avoid monitor-seam
    // oscillation while still applying the exact logical size and clip region.
    x = dpi_suggested->left;
    y = dpi_suggested->top;
  } else {
    const LONG raw_x = entering
        ? (work.right - width - margin)
        : (dpi_suggested ? dpi_suggested->left : rect.left);
    const LONG raw_y = entering
        ? (work.bottom - expanded - margin)
        : (dpi_suggested ? dpi_suggested->top : rect.top);
    x = std::clamp<LONG>(raw_x, work.left, std::max<LONG>(work.left, work.right - width));
    y = std::clamp<LONG>(raw_y, work.top, std::max<LONG>(work.top, work.bottom - expanded));
  }
  // The system move loop owns the origin, including across a monitor seam,
  // except on WM_DPICHANGED where Windows expects the suggested origin.
  const bool allow_move = !floating_moving_ || dpi_suggested != nullptr;
  const UINT flags = SWP_NOACTIVATE | (entering ? SWP_FRAMECHANGED : SWP_NOZORDER) |
                     (allow_move ? 0 : SWP_NOMOVE);
  // Clip the actual HWND so neither the hidden Flutter surface nor the
  // rounded corners intercept clicks intended for the desktop.
  const double progress = std::clamp(
      static_cast<double>(logical_height - geometry.collapsed_height) /
          static_cast<double>(geometry.expanded_height - geometry.collapsed_height),
      0.0, 1.0);
  const double logical_diameter = geometry.collapsed_height * (1.0 - progress) +
                                  2.0 * geometry.expanded_radius * progress;
  const int diameter = static_cast<int>(std::lround(logical_diameter * dpi / 96.0));
  const bool position_changed = entering || (allow_move && (rect.left != x || rect.top != y));
  const int current_w = rect.right - rect.left;
  const int current_h = rect.bottom - rect.top;
  const bool size_changed = entering || current_w != width || current_h != height;
  const bool region_changed =
      entering || applied_floating_pixel_width_ != width ||
      applied_floating_pixel_height_ != height || applied_floating_rgn_diameter_ != diameter;
  if (!position_changed && !size_changed && !region_changed) {
    floating_height_ = logical_height;
    return;
  }

  HRGN region = nullptr;
  if (region_changed) {
    region = CreateRoundRectRgn(0, 0, width + 1, height + 1, diameter, diameter);
    if (!region) winrt::throw_last_error();
  }
  const bool shrinking_bounds =
      !entering && width <= current_w && height <= current_h &&
      (width < current_w || height < current_h);
  if (region && shrinking_bounds) {
    if (!SetWindowRgn(window_, region, FALSE)) {
      DeleteObject(region);
      throw std::runtime_error("Failed to clip floating player");
    }
    region = nullptr;
    applied_floating_pixel_width_ = width;
    applied_floating_pixel_height_ = height;
    applied_floating_rgn_diameter_ = diameter;
  }
  if (position_changed || size_changed) {
    UINT effective_flags = flags;
    if (!position_changed) effective_flags |= SWP_NOMOVE;
    if (!size_changed) effective_flags |= SWP_NOSIZE;
    if (!entering) effective_flags |= SWP_NOCOPYBITS;
    if (!SetWindowPos(window_, HWND_TOPMOST, x, y, width, height, effective_flags)) {
      if (region) DeleteObject(region);
      winrt::throw_last_error();
    }
  }
  if (region) {
    if (!SetWindowRgn(window_, region, (entering || dpi_suggested != nullptr) ? TRUE : FALSE)) {
      DeleteObject(region);
      throw std::runtime_error("Failed to clip floating player");
    }
    applied_floating_pixel_width_ = width;
    applied_floating_pixel_height_ = height;
    applied_floating_rgn_diameter_ = diameter;
  }
  floating_height_ = logical_height;
}

void DesktopIntegration::SetFloatingPlayer(bool enabled) {
  if (floating_player_ == enabled) return;
  CancelCaptionPress();
  if (enabled) {
    if (fullscreen_ || quitting_ || ending_session_ || !IsWindowVisible(window_)) {
      throw std::runtime_error("The main window is unavailable");
    }
    if (!GetWindowPlacement(window_, &floating_player_restore_)) winrt::throw_last_error();
    SavePlacement();
    floating_player_ = true;
    UpdateTheme();
    if (IsZoomed(window_) || IsIconic(window_)) ShowWindow(window_, SW_RESTORE);
    SetWindowLongPtr(window_, GWL_STYLE, kFramelessWindowStyle | WS_VISIBLE);
    try {
      ResizeFloatingPlayer(floating_geometry_.collapsed_height, true);
    } catch (...) {
      SetFloatingPlayer(false);
      throw;
    }
  } else {
    floating_player_ = false;
    floating_moving_ = false;
    floating_height_ = 0;
    applied_floating_pixel_width_ = 0;
    applied_floating_pixel_height_ = 0;
    applied_floating_rgn_diameter_ = -1;
    SetWindowLongPtr(window_, GWL_STYLE,
                    Win32Window::kMainWindowStyle | (GetWindowLongPtr(window_, GWL_STYLE) & WS_VISIBLE));
    const bool frame_restored = SetWindowPos(window_, HWND_NOTOPMOST, 0, 0, 0, 0,
        SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_FRAMECHANGED | SWP_NOREDRAW) != FALSE;
    if (!SetWindowPlacement(window_, &floating_player_restore_) || !frame_restored) {
      ShowWindow(window_, SW_RESTORE);
    }
    // Clear the floating capsule clip region after placement restores so the
    // compact capsule never flashes unclipped square corners.
    SetWindowRgn(window_, nullptr, FALSE);
    UpdateTheme();
    PublishWindowMaximized();
  }
  UpdateHitTestMetrics();
  if (ready_) desktop_->InvokeMethod("floatingPlayer", std::make_unique<Value>(floating_player_));
}

void DesktopIntegration::RunWindowCommand(const std::string& command) {
  UINT message = WM_SYSCOMMAND;
  WPARAM param;
  LPARAM position = 0;
  if (command == "systemMenu") {
    POINT cursor{};
    if (!GetCursorPos(&cursor)) winrt::throw_last_error();
    message = kShowSystemMenu;
    param = 0;
    position = MAKELPARAM(cursor.x, cursor.y);
  } else if (command == "drag") {
    POINT cursor{};
    if (!GetCursorPos(&cursor)) winrt::throw_last_error();
    ReleaseCapture();
    message = WM_NCLBUTTONDOWN;
    param = HTCAPTION;
    position = MAKELPARAM(cursor.x, cursor.y);
  } else if (command == "minimize") {
    param = SC_MINIMIZE;
  } else if (command == "toggleMaximized") {
    param = IsZoomed(window_) ? SC_RESTORE : SC_MAXIMIZE;
  } else if (command == "close") {
    param = SC_CLOSE;
  } else {
    throw std::invalid_argument("command");
  }
  if (!PostMessage(window_, message, param, position)) winrt::throw_last_error();
}

void DesktopIntegration::SetCaptionButtonState(const char* state) {
  if (caption_button_state_ == state) return;
  caption_button_state_ = state;
  if (ready_) {
    desktop_->InvokeMethod("captionButtonState", std::make_unique<Value>(caption_button_state_));
  }
}

void DesktopIntegration::CancelCaptionPress() {
  if (caption_pressed_) {
    caption_pressed_ = false;
    if (GetCapture() == window_) ReleaseCapture();
  }
  SetCaptionButtonState("normal");
}

void DesktopIntegration::PublishWindowMaximized() {
  if (!ready_ || fullscreen_ || floating_player_ || IsIconic(window_)) return;
  const bool maximized = IsZoomed(window_) != FALSE ||
      (!initial_shown_ && initial_show_command_ == SW_SHOWMAXIMIZED);
  if (window_maximized_ == maximized) return;
  window_maximized_ = maximized;
  desktop_->InvokeMethod("windowMaximized", std::make_unique<Value>(maximized));
}
std::optional<LRESULT> DesktopIntegration::HandleMessage(UINT message, WPARAM wp, LPARAM lp) {
  if (message == WM_ERASEBKGND && !floating_player_) return 1;
  if (message == WM_NCACTIVATE && !IsIconic(window_)) {
    // The window has no visible native non-client area. Calling
    // DefWindowProc here lets DWM repaint the overlapped frame during focus
    // changes, which produces the transient white border around Flutter.
    return TRUE;
  }
  if (message == WM_NCPAINT && !IsIconic(window_)) return 0;
  if (floating_player_ && (message == WM_ENTERSIZEMOVE || message == WM_EXITSIZEMOVE)) {
    floating_moving_ = message == WM_ENTERSIZEMOVE;
    if (!floating_moving_) PostMessage(window_, kRelayoutPlayer, 0, 0);
    if (ready_) {
      desktop_->InvokeMethod("floatingPlayerDragging", std::make_unique<Value>(floating_moving_));
    }
  }
  // Track the system size/move loop without treating plain title-bar drags as
  // resize events; publish windowResizing only once WM_SIZING fires or the
  // client dimensions actually change.
  if (message == WM_ENTERSIZEMOVE && !floating_player_) {
    in_size_move_ = true;
    RECT client{};
    if (GetClientRect(window_, &client)) {
      size_move_client_size_ = {client.right - client.left, client.bottom - client.top};
    } else {
      size_move_client_size_ = {0, 0};
    }
  } else if (message == WM_SIZING && !floating_player_ && in_size_move_ && ready_ &&
             !window_resizing_) {
    window_resizing_ = true;
    desktop_->InvokeMethod("windowResizing", std::make_unique<Value>(true));
  } else if (message == WM_EXITSIZEMOVE) {
    in_size_move_ = false;
    if (window_resizing_) {
      window_resizing_ = false;
      desktop_->InvokeMethod("windowResizing", std::make_unique<Value>(false));
    }
  }
  if (floating_player_ && message == WM_DPICHANGED && floating_height_ > 0) {
    // Handle WM_DPICHANGED directly before Win32Window::MessageHandler so the
    // floating player updates position, size, and rounded HRGN in one step
    // without a 1-frame clip mismatch from a prior SetWindowPos.
    const auto* suggested = reinterpret_cast<const RECT*>(lp);
    const UINT new_dpi = HIWORD(wp) ? HIWORD(wp) : SafeWindowDpi(window_);
    try {
      ResizeFloatingPlayer(floating_height_, false, suggested, new_dpi);
    } catch (const std::exception& error) {
      std::cerr << "Floating player DPI relayout failed: " << error.what() << std::endl;
    }
    UpdateHitTestMetrics();
    if (deferred_init_done_) AddTray();
    return 0;
  } else if (floating_player_ && (message == WM_DISPLAYCHANGE ||
                                  (message == WM_SETTINGCHANGE && wp == SPI_SETWORKAREA))) {
    PostMessage(window_, kRelayoutPlayer, 0, 0);
  }
  if (message == kRelayoutPlayer) {
    if (floating_player_ && floating_height_ > 0) {
      try {
        ResizeFloatingPlayer(floating_height_, false);
      } catch (const std::exception& error) {
        std::cerr << "Floating player relayout failed: " << error.what() << std::endl;
      }
    }
    return 0;
  }
  if (floating_player_ && message == WM_SYSCOMMAND && (wp & 0xFFF0) == SC_MAXIMIZE) return 0;
  if (floating_player_ && message == WM_GETMINMAXINFO) return 0;
  if (message == WM_NCCALCSIZE && !fullscreen_) {
    // The maximized overlapped frame extends beyond the visible work area.
    if (wp == TRUE && IsZoomed(window_) && !floating_player_) {
      FitMaximizedClient(window_, reinterpret_cast<NCCALCSIZE_PARAMS*>(lp)->rgrc[0]);
    }
    return 0;
  }
  if (message == WM_WINDOWPOSCHANGING && content_ &&
      !floating_player_ && IsWindowVisible(window_) && !IsIconic(window_)) {
    // Pre-size the Flutter child before the parent commits its new bounds to
    // DWM during drags, maximize/restore, snap layouts, or single-axis growth.
    const auto* pos = reinterpret_cast<const WINDOWPOS*>(lp);
    if (pos && !(pos->flags & (SWP_NOSIZE | SWP_HIDEWINDOW)) &&
        pos->cx > 0 && pos->cy > 0) {
      RECT current{};
      if (GetWindowRect(window_, &current)) {
        const LONG current_w = current.right - current.left;
        const LONG current_h = current.bottom - current.top;
        const bool size_changed = pos->cx != current_w || pos->cy != current_h;
        const bool origin_moved =
            !(pos->flags & SWP_NOMOVE) &&
            (pos->x != current.left || pos->y != current.top);
        const bool growing = pos->cx > current_w || pos->cy > current_h;
        if (size_changed && (origin_moved || growing)) {
          int target_w = pos->cx;
          int target_h = pos->cy;
          if (!fullscreen_) {
            const LONG target_left = (pos->flags & SWP_NOMOVE) ? current.left : pos->x;
            const LONG target_top = (pos->flags & SWP_NOMOVE) ? current.top : pos->y;
            RECT target{target_left, target_top,
                        target_left + pos->cx, target_top + pos->cy};
            const HMONITOR target_monitor =
                MonitorFromRect(&target, MONITOR_DEFAULTTONEAREST);
            MONITORINFO monitor{sizeof(monitor)};
            if (target_monitor && GetMonitorInfoW(target_monitor, &monitor)) {
              const RECT& work = monitor.rcWork;
              const bool covers_work =
                  target.left <= work.left && target.top <= work.top &&
                  target.right >= work.right && target.bottom >= work.bottom;
              const bool exceeds_work =
                  (target.right - target.left) > (work.right - work.left) ||
                  (target.bottom - target.top) > (work.bottom - work.top);
              if (covers_work && (exceeds_work || IsZoomed(window_))) {
                RECT max_client = target;
                FitMaximizedClientForMonitor(target_monitor, max_client);
                target_w = max_client.right - max_client.left;
                target_h = max_client.bottom - max_client.top;
              }
            }
          }
          RECT child_client{};
          if (target_w > 0 && target_h > 0 &&
              (!GetClientRect(content_, &child_client) ||
               child_client.right != target_w || child_client.bottom != target_h)) {
            SetWindowPos(content_, nullptr, 0, 0, target_w, target_h,
                         SWP_NOACTIVATE | SWP_NOZORDER | SWP_NOREDRAW |
                             SWP_NOCOPYBITS);
          }
        }
      }
    }
  }
  if (message == WM_NCHITTEST) {
    const LRESULT hit = CaptionHit({GET_X_LPARAM(lp), GET_Y_LPARAM(lp)});
    if (hit != HTNOWHERE) return hit;
  }
  if (message == kShowSystemMenu) {
    ShowSystemMenu({GET_X_LPARAM(lp), GET_Y_LPARAM(lp)});
    return 0;
  }
  if (message == WM_NCMOUSEMOVE && !caption_pressed_) {
    if (wp == HTMAXBUTTON && caption_visible_ && !fullscreen_ && !floating_player_) {
      if (caption_button_state_ != "hovered") {
        TRACKMOUSEEVENT track{sizeof(track), TME_LEAVE | TME_NONCLIENT, window_, 0};
        TrackMouseEvent(&track);
        SetCaptionButtonState("hovered");
      }
    } else {
      SetCaptionButtonState("normal");
    }
    // Leave non-client hover handling to Windows for Snap Layouts.
  }
  if (message == WM_NCMOUSELEAVE && !caption_pressed_) SetCaptionButtonState("normal");
  if (message == WM_NCRBUTTONUP &&
      wp == HTMAXBUTTON && caption_visible_ && !fullscreen_ && !floating_player_) {
    ShowSystemMenu({GET_X_LPARAM(lp), GET_Y_LPARAM(lp)});
    return 0;
  }
  if ((message == WM_NCLBUTTONDOWN || message == WM_NCLBUTTONDBLCLK) &&
      wp == HTMAXBUTTON && caption_visible_ && !fullscreen_ && !floating_player_) {
    SetCapture(window_);
    caption_pressed_ = GetCapture() == window_;
    if (caption_pressed_) SetCaptionButtonState("pressed");
    return 0;
  }
  if (caption_pressed_ && (message == WM_MOUSEMOVE || message == WM_LBUTTONUP)) {
    POINT point{GET_X_LPARAM(lp), GET_Y_LPARAM(lp)};
    const bool inside = ClientToScreen(window_, &point) && CaptionHit(point) == HTMAXBUTTON;
    if (message == WM_LBUTTONUP) {
      CancelCaptionPress();
      if (inside) PostMessage(window_, WM_SYSCOMMAND, IsZoomed(window_) ? SC_RESTORE : SC_MAXIMIZE, 0);
    } else {
      SetCaptionButtonState(inside ? "pressed" : "normal");
    }
    return 0;
  }
  if ((message == WM_CAPTURECHANGED && caption_pressed_) || message == WM_CANCELMODE ||
      (message == WM_ACTIVATE && LOWORD(wp) == WA_INACTIVE) || message == WM_CLOSE) {
    CancelCaptionPress();
  }
  if (message == WM_SIZE) {
    if (wp != SIZE_MINIMIZED) hide_when_tray_ready_ = false;
    if (in_size_move_ && !floating_player_ && ready_ && !window_resizing_ &&
        wp != SIZE_MINIMIZED) {
      const LONG next_width = LOWORD(lp);
      const LONG next_height = HIWORD(lp);
      if (next_width != size_move_client_size_.cx ||
          next_height != size_move_client_size_.cy) {
        window_resizing_ = true;
        desktop_->InvokeMethod("windowResizing", std::make_unique<Value>(true));
      }
    }
    UpdateHitTestBounds();
    PublishWindowMaximized();
  }
  if (message == WM_MOVE) {
    UpdateHitTestBounds();
  }
  if (message == WM_DPICHANGED || message == WM_DISPLAYCHANGE) {
    UpdateHitTestMetrics();
    if (message == WM_DPICHANGED && deferred_init_done_) AddTray();
  }
  if (message == WM_DWMCOLORIZATIONCOLORCHANGED ||
      message == WM_THEMECHANGED ||
      message == WM_SYSCOLORCHANGE) {
    UpdateTheme();
    if (message == WM_DWMCOLORIZATIONCOLORCHANGED) return 0;
  }
  if (message == WM_SETTINGCHANGE) {
    UpdateHitTestMetrics();
    if (lp == 0 ||
        (theme_mode_ == "system" &&
         _wcsicmp(reinterpret_cast<const wchar_t*>(lp), L"ImmersiveColorSet") == 0)) {
      UpdateTheme();
    }
  }
  if (message == kDeferredInit) { CompleteDeferredInit(); return 0; }
  if (message == kDeferredMediaInit) { CompleteDeferredMediaInit(); return 0; }
  if (message == ScheduledTasks::kReply) { scheduled_tasks_->Reply(); return 0; }
  if (message == NetworkProxy::kReply) { network_proxy_->Reply(); return 0; }
  if (message == kAsyncIoReply) { ReplyAsyncIo(); return 0; }
  if (auto action = media_->HandleMessage(message, wp, lp)) {
    if (*action == "showWindow") Show();
    else if (!action->empty()) Action(*action);
    return 0;
  }
  if (message == kTaskbarCreated) {
    AddTray(true);
    return 0;
  }
  if (message == kTrayRegistrationComplete) {
    if (!first_frame_ready_ || quitting_ || ending_session_) return 0;
    bool added;
    {
      std::lock_guard<std::mutex> lock(tray_state_->mutex);
      if (tray_state_->worker_running || tray_state_->pending) return 0;
      added = tray_state_->added;
    }
    if (added && hide_when_tray_ready_ && IsIconic(window_)) {
      ShowWindow(window_, SW_HIDE);
      Action("background");
    } else if (!added && !IsWindowVisible(window_)) {
      // Keep a taskbar entry when Explorer could not create a tray entry.
      ShowWindow(window_, SW_SHOWMINNOACTIVE);
    }
    hide_when_tray_ready_ = false;
    return 0;
  }
  if (message == kActivate) {
    if (quitting_ || ending_session_) return 0;
    Activate(wp == 0);
    return kActivateAccepted;
  }
  if (message == WM_EXITSIZEMOVE) {
    UpdateHitTestBounds();
    SavePlacement();
  }
  // A previously queued tray exit must not destroy the engine during the reply wait.
  if (message == WM_CLOSE && ending_session_) return 0;
  if (message == WM_CLOSE) {
    if (quitting_) return std::nullopt;
    SavePlacement();
    if (!first_frame_ready_ && !ready_) {
      quitting_ = true;
      return std::nullopt;
    }
    if (!close_to_tray_) {
      Action("exit");
      return 0;
    }
    if (!tray_state_->IsAdded()) {
      // Keep the taskbar entry reachable until Explorer owns the tray icon.
      if (floating_player_) SetFloatingPlayer(false);
      hide_when_tray_ready_ = true;
      ShowWindow(window_, SW_MINIMIZE);
      AddTray();
      return 0;
    }
    ShowWindow(window_, SW_HIDE);
    Action("background");
    return 0;
  }
  if (message == WM_QUERYENDSESSION) return TRUE;
  if (message == WM_ENDSESSION) {
    if (wp) EndSession();
    return 0;
  }
  if (message == kExit) { Action("exit"); return 0; }
  if (message == WM_GETMINMAXINFO && !fullscreen_) {
    const auto dpi = SafeWindowDpi(window_);
    auto info = reinterpret_cast<MINMAXINFO*>(lp);
    info->ptMinTrackSize = {MulDiv(960, dpi, 96), MulDiv(600, dpi, 96)};
    return 0;
  }
  if (message == kTray) {
    if (LOWORD(lp) == WM_LBUTTONUP || LOWORD(lp) == WM_LBUTTONDBLCLK) Show();
    if (LOWORD(lp) == WM_RBUTTONUP) ShowTrayMenu();
    return 0;
  }
  return std::nullopt;
}
