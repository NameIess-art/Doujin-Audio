#include "scheduled_tasks.h"
#include <windows.h>
#include <taskschd.h>
#include <comdef.h>
#include <winrt/base.h>
#include <algorithm>
#include <cstdint>
#include <limits>
#include <memory>
#include <mutex>
#include <optional>
#include <set>
#include <stdexcept>
#include <string>
#include <sddl.h>
#include <utility>
#include <vector>

namespace {
constexpr auto kWindowClosed = "Window closed before scheduled task sync completed";

const flutter::EncodableValue& RequiredValue(
    const flutter::EncodableMap& map, const char* key) {
  const auto it = map.find(flutter::EncodableValue(key));
  if (it == map.end()) throw std::invalid_argument(key);
  return it->second;
}

int64_t CheckedInteger(const flutter::EncodableValue& value, const char* key,
                       int64_t minimum, int64_t maximum) {
  int64_t number;
  if (const auto wide_number = std::get_if<int64_t>(&value)) number = *wide_number;
  else if (const auto narrow_number = std::get_if<int32_t>(&value)) number = *narrow_number;
  else throw std::invalid_argument(key);
  if (number < minimum || number > maximum) throw std::invalid_argument(key);
  return number;
}

std::optional<int64_t> RequiredNullableInteger(
    const flutter::EncodableMap& map, const char* key, int64_t minimum,
    int64_t maximum = std::numeric_limits<int64_t>::max()) {
  const auto& value = RequiredValue(map, key);
  if (std::holds_alternative<std::monostate>(value)) return std::nullopt;
  return CheckedInteger(value, key, minimum, maximum);
}

int64_t Millis(const flutter::EncodableMap& map, const char* key) {
  constexpr int64_t max_filetime_ms =
      (std::numeric_limits<int64_t>::max() - 116444736000000000LL) / 10000;
  return RequiredNullableInteger(map, key, 0, max_filetime_ms).value_or(0);
}

void ValidateTimerSyncArguments(const flutter::EncodableMap& map) {
  RequiredNullableInteger(map, "timerMode", 0, 1);
  RequiredNullableInteger(map, "timerDurationMs", 1);
  const auto require_range = [&map](const char* key, int32_t maximum) {
    CheckedInteger(RequiredValue(map, key), key, 0, maximum);
  };
  require_range("generation", std::numeric_limits<int32_t>::max());
  require_range("autoResumeHour", 23);
  require_range("autoResumeMinute", 59);
  for (const auto key : {"timerWaitingForPlayback", "autoResumeEnabled"}) {
    if (!std::holds_alternative<bool>(RequiredValue(map, key))) {
      throw std::invalid_argument(key);
    }
  }
  const auto stop = map.find(flutter::EncodableValue("stopAfterCurrentTrack"));
  if (stop != map.end() && !std::holds_alternative<std::monostate>(stop->second) &&
      !std::holds_alternative<bool>(stop->second)) {
    throw std::invalid_argument("stopAfterCurrentTrack");
  }
  const auto ids = std::get_if<flutter::EncodableList>(&RequiredValue(map, "pausedSessionIds"));
  if (!ids) throw std::invalid_argument("pausedSessionIds");
  std::set<std::string> unique_ids;
  for (const auto& value : *ids) {
    const auto text = std::get_if<std::string>(&value);
    if (!text) throw std::invalid_argument("pausedSessionIds");
    const auto start = text->find_first_not_of(" \t\n\r\f\v");
    const auto end = text->find_last_not_of(" \t\n\r\f\v");
    if (start == std::string::npos ||
        !unique_ids.insert(text->substr(start, end - start + 1)).second) {
      throw std::invalid_argument("pausedSessionIds");
    }
  }
}

std::wstring Boundary(int64_t milliseconds) {
  ULARGE_INTEGER ticks;
  ticks.QuadPart = static_cast<uint64_t>(milliseconds) * 10000 + 116444736000000000ULL;
  FILETIME ft{ticks.LowPart, ticks.HighPart};
  SYSTEMTIME time{};
  if (!FileTimeToSystemTime(&ft, &time)) {
    throw std::invalid_argument("Timestamp is outside the supported Windows date range");
  }
  wchar_t text[40];
  swprintf_s(text, L"%04u-%02u-%02uT%02u:%02u:%02uZ", time.wYear, time.wMonth,
             time.wDay, time.wHour, time.wMinute, time.wSecond);
  return text;
}

struct ProcessTaskIdentity {
  std::wstring user_sid;
  std::wstring task_name;
  std::wstring executable;
};

const ProcessTaskIdentity& GetProcessTaskIdentity() {
  static const ProcessTaskIdentity identity = [] {
    ProcessTaskIdentity info;
    HANDLE raw_token = nullptr;
    if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &raw_token)) {
      winrt::throw_last_error();
    }
    winrt::handle token(raw_token);
    DWORD token_size = 0;
    GetTokenInformation(token.get(), TokenUser, nullptr, 0, &token_size);
    if (token_size == 0) winrt::throw_last_error();
    std::vector<BYTE> token_data(token_size);
    if (!GetTokenInformation(token.get(), TokenUser, token_data.data(),
                             token_size, &token_size)) {
      winrt::throw_last_error();
    }
    LPWSTR raw_sid = nullptr;
    if (!ConvertSidToStringSidW(
            reinterpret_cast<TOKEN_USER*>(token_data.data())->User.Sid,
            &raw_sid)) {
      winrt::throw_last_error();
    }
    const std::unique_ptr<wchar_t, decltype(&LocalFree)> sid_guard(raw_sid, LocalFree);
    info.user_sid = raw_sid;
#ifdef _DEBUG
    info.task_name = L"DoujinAudio-Timer-Debug-" + info.user_sid;
#else
    info.task_name = L"DoujinAudio-Timer-" + info.user_sid;
#endif
    std::wstring path(MAX_PATH, L'\0');
    for (;;) {
      const DWORD length =
          GetModuleFileNameW(nullptr, path.data(), static_cast<DWORD>(path.size()));
      if (length == 0) winrt::throw_last_error();
      if (length < path.size()) {
        path.resize(length);
        break;
      }
      if (path.size() >= 32768) winrt::throw_last_error();
      path.resize(std::min<size_t>(path.size() * 2, 32768));
    }
    info.executable = std::move(path);
    return info;
  }();
  return identity;
}

void ReplySuccess(flutter::MethodResult<flutter::EncodableValue>& result) {
  using Value = flutter::EncodableValue;
  result.Success(Value(flutter::EncodableMap{
      {Value("ok"), Value(true)}, {Value("value"), Value()}}));
}

void ReplyFailure(flutter::MethodResult<flutter::EncodableValue>& result,
                  const std::string& code, const std::string& message) {
  using Value = flutter::EncodableValue;
  const std::string resolved_code = code.empty() ? "platform_error" : code;
  const std::string resolved_message =
      message.empty() ? "Platform operation failed" : message;
  result.Success(Value(flutter::EncodableMap{
      {Value("ok"), Value(false)},
      {Value("errorCode"), Value(resolved_code)},
      {Value("error"), Value(resolved_message)},
      {Value("details"), Value()}}));
}

class TaskSchedulerSession {
 public:
  void Sync(int64_t end, int64_t resume) {
    const bool reused = connected_;
    try {
      SyncOnce(end, resume);
    } catch (const winrt::hresult_error&) {
      if (!reused) throw;
      // Retry once with a fresh COM connection if the service restarted.
      Reset();
      SyncOnce(end, resume);
    } catch (const _com_error&) {
      if (!reused) throw;
      Reset();
      SyncOnce(end, resume);
    }
  }

  void Reset() {
    folder_ = nullptr;
    service_ = nullptr;
    connected_ = false;
  }

 private:
  void EnsureConnected() {
    if (connected_ && service_ && folder_) return;
    Reset();
    auto service = winrt::create_instance<ITaskService>(CLSID_TaskScheduler);
    winrt::check_hresult(
        service->Connect(_variant_t(), _variant_t(), _variant_t(), _variant_t()));
    winrt::com_ptr<ITaskFolder> folder;
    winrt::check_hresult(service->GetFolder(_bstr_t(L"\\"), folder.put()));
    service_ = std::move(service);
    folder_ = std::move(folder);
    connected_ = true;
  }

  void SyncOnce(int64_t end, int64_t resume) {
    using winrt::check_hresult;
    EnsureConnected();
    const auto& identity = GetProcessTaskIdentity();
    if (end <= 0 && resume <= 0) {
      const auto hr = folder_->DeleteTask(_bstr_t(identity.task_name.c_str()), 0);
      if (hr != HRESULT_FROM_WIN32(ERROR_FILE_NOT_FOUND)) check_hresult(hr);
      return;
    }
    winrt::com_ptr<ITaskDefinition> task;
    check_hresult(service_->NewTask(0, task.put()));
    winrt::com_ptr<IRegistrationInfo> registration;
    check_hresult(task->get_RegistrationInfo(registration.put()));
    check_hresult(registration->put_Description(
        _bstr_t(L"Restore pending playback timers for this user.")));
    winrt::com_ptr<IPrincipal> principal;
    check_hresult(task->get_Principal(principal.put()));
    check_hresult(principal->put_LogonType(TASK_LOGON_INTERACTIVE_TOKEN));
    check_hresult(principal->put_RunLevel(TASK_RUNLEVEL_LUA));
    winrt::com_ptr<ITaskSettings> settings;
    check_hresult(task->get_Settings(settings.put()));
    check_hresult(settings->put_WakeToRun(VARIANT_TRUE));
    // A missed timer must not launch the app after Windows starts again.
    check_hresult(settings->put_StartWhenAvailable(VARIANT_FALSE));
    check_hresult(settings->put_DisallowStartIfOnBatteries(VARIANT_FALSE));
    check_hresult(settings->put_StopIfGoingOnBatteries(VARIANT_FALSE));
    check_hresult(settings->put_ExecutionTimeLimit(_bstr_t(L"PT0S")));
    check_hresult(settings->put_MultipleInstances(TASK_INSTANCES_IGNORE_NEW));
    winrt::com_ptr<ITriggerCollection> triggers;
    check_hresult(task->get_Triggers(triggers.put()));
    for (const auto at : {end, resume}) {
      if (at <= 0) continue;
      winrt::com_ptr<ITrigger> trigger;
      check_hresult(triggers->Create(TASK_TRIGGER_TIME, trigger.put()));
      check_hresult(trigger->put_StartBoundary(_bstr_t(Boundary(at).c_str())));
    }
    winrt::com_ptr<IActionCollection> actions;
    check_hresult(task->get_Actions(actions.put()));
    winrt::com_ptr<IAction> action;
    check_hresult(actions->Create(TASK_ACTION_EXEC, action.put()));
    auto exec = action.as<IExecAction>();
    check_hresult(exec->put_Path(_bstr_t(identity.executable.c_str())));
    check_hresult(exec->put_Arguments(_bstr_t(L"--background")));
    winrt::com_ptr<IRegisteredTask> registered;
    check_hresult(folder_->RegisterTaskDefinition(
        _bstr_t(identity.task_name.c_str()), task.get(), TASK_CREATE_OR_UPDATE,
        _variant_t(identity.user_sid.c_str()), _variant_t(),
        TASK_LOGON_INTERACTIVE_TOKEN, _variant_t(), registered.put()));
  }

  winrt::com_ptr<ITaskService> service_;
  winrt::com_ptr<ITaskFolder> folder_;
  bool connected_ = false;
};
}  // namespace

void SyncScheduledTasks(const flutter::EncodableMap& payload) {
  const auto end = Millis(payload, "timerEndsAtWallClockMs");
  const auto resume = Millis(payload, "autoResumeAtMs");
  TaskSchedulerSession session;
  session.Sync(end, resume);
}

struct ScheduledTasks::State {
  struct Request {
    int64_t end_ms = 0;
    int64_t resume_ms = 0;
    std::pair<int64_t, int64_t> seconds_key{0, 0};
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result;
    std::string error;
    std::string error_code = "platform_error";
    bool completed = false;

    void Reply() {
      if (!result) return;
      if (!completed) ReplyFailure(*result, "platform_error", kWindowClosed);
      else if (!error.empty()) ReplyFailure(*result, error_code, error);
      else ReplySuccess(*result);
      result.reset();
    }
  };

  std::mutex mutex;
  HWND window = nullptr;
  std::shared_ptr<Request> queued;
  std::vector<std::shared_ptr<Request>> pending;
  std::optional<std::pair<int64_t, int64_t>> last_synced_seconds;
  bool stopping = false;
  bool worker_running = false;
  bool reply_posted = false;

  static void CALLBACK RunWorker(PTP_CALLBACK_INSTANCE instance, void* context) {
    CallbackMayRunLong(instance);
    const std::unique_ptr<std::shared_ptr<State>> owner(
        static_cast<std::shared_ptr<State>*>(context));
    (*owner)->RunQueuedRequests();
  }

  void RunQueuedRequests() {
    const auto apartment = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    {
      TaskSchedulerSession session;
      for (;;) {
        std::shared_ptr<Request> request;
        {
          std::lock_guard<std::mutex> lock(mutex);
          if (stopping || !window || !queued) {
            worker_running = false;
            break;
          }
          request = std::move(queued);
        }
        std::string error;
        std::string error_code = "platform_error";
        try {
          if (FAILED(apartment) && apartment != RPC_E_CHANGED_MODE) {
            winrt::check_hresult(apartment);
          }
          session.Sync(request->end_ms, request->resume_ms);
        } catch (const std::invalid_argument& e) {
          error = e.what();
          error_code = "invalid_argument";
        } catch (const winrt::hresult_error& e) {
          error = winrt::to_string(e.message());
        } catch (const _com_error& e) {
          error = winrt::to_string(e.ErrorMessage());
        } catch (const std::exception& e) {
          error = e.what();
        }
        {
          std::lock_guard<std::mutex> lock(mutex);
          if (error.empty()) {
            last_synced_seconds = request->seconds_key;
          } else {
            last_synced_seconds.reset();
          }
          if (stopping || !window) {
            worker_running = false;
            break;
          }
          request->error = std::move(error);
          request->error_code = std::move(error_code);
          request->completed = true;
        }
        bool posted = false;
        bool aborted = false;
        for (int attempt = 0; attempt < 200; ++attempt) {
          {
            std::lock_guard<std::mutex> lock(mutex);
            if (stopping || !window || reply_posted) {
              aborted = true;
              break;
            }
            if (PostMessage(window, kReply, 0, 0)) {
              reply_posted = true;
              posted = true;
              break;
            }
            if (GetLastError() == ERROR_INVALID_WINDOW_HANDLE) {
              aborted = true;
              break;
            }
          }
          Sleep(10);
        }
        if (!posted && !aborted) {
          OutputDebugStringW(
              L"DoujinAudio: ScheduledTasks failed to post reply message after 200 attempts\n");
        }
      }
    }
    if (SUCCEEDED(apartment)) CoUninitialize();
  }
};

ScheduledTasks::ScheduledTasks(HWND window) : state_(std::make_shared<State>()) {
  state_->window = window;
}

ScheduledTasks::~ScheduledTasks() {
  std::vector<std::shared_ptr<State::Request>> pending;
  {
    std::lock_guard<std::mutex> lock(state_->mutex);
    state_->stopping = true;
    state_->window = nullptr;
    state_->queued.reset();
    pending.swap(state_->pending);
  }
  // Task Scheduler COM calls cannot be cancelled reliably; complete pending
  // channel replies on the platform thread immediately without blocking teardown.
  for (const auto& request : pending) request->Reply();
}

void ScheduledTasks::Sync(const flutter::EncodableMap& payload,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>& result) {
  // Validate synchronously so malformed payloads fail immediately without
  // scheduling a threadpool worker or displacing a valid queued sync.
  ValidateTimerSyncArguments(payload);
  const auto end_ms = Millis(payload, "timerEndsAtWallClockMs");
  const auto resume_ms = Millis(payload, "autoResumeAtMs");
  const std::pair<int64_t, int64_t> seconds_key{
      end_ms > 0 ? end_ms / 1000 : -1,
      resume_ms > 0 ? resume_ms / 1000 : -1,
  };
  std::shared_ptr<State::Request> superseded;
  const char* failure = nullptr;
  bool deduplicated = false;
  {
    std::lock_guard<std::mutex> lock(state_->mutex);
    if (state_->stopping || !state_->window) {
      failure = kWindowClosed;
    } else if (!state_->worker_running && !state_->queued &&
               state_->last_synced_seconds == seconds_key) {
      deduplicated = true;
    } else {
      const auto request = std::make_shared<State::Request>();
      request->end_ms = end_ms;
      request->resume_ms = resume_ms;
      request->seconds_key = seconds_key;
      request->result = std::move(result);
      if (!state_->worker_running) {
        auto owner = std::make_unique<std::shared_ptr<State>>(state_);
        if (TrySubmitThreadpoolCallback(State::RunWorker, owner.get(), nullptr)) {
          owner.release();
          state_->worker_running = true;
        } else {
          result = std::move(request->result);
          failure = "Unable to schedule task sync";
        }
      }
      if (!failure) {
        if (state_->queued) {
          superseded = std::move(state_->queued);
          auto& pending = state_->pending;
          pending.erase(std::remove(pending.begin(), pending.end(), superseded),
                        pending.end());
        }
        state_->queued = request;
        state_->pending.push_back(request);
      }
    }
  }
  if (failure || deduplicated) {
    if (failure) ReplyFailure(*result, "platform_error", failure);
    else ReplySuccess(*result);
    result.reset();
  } else if (superseded && superseded->result) {
    ReplySuccess(*superseded->result);
    superseded->result.reset();
  }
}

void ScheduledTasks::Reply() {
  std::vector<std::shared_ptr<State::Request>> replies;
  {
    std::lock_guard<std::mutex> lock(state_->mutex);
    state_->reply_posted = false;
    auto& pending = state_->pending;
    for (auto it = pending.begin(); it != pending.end();) {
      if ((*it)->completed) {
        replies.push_back(std::move(*it));
        it = pending.erase(it);
      } else {
        ++it;
      }
    }
  }
  for (const auto& reply : replies) reply->Reply();
}
