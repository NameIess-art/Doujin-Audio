#pragma once

#include <windows.h>
#include <mutex>

// The worker and UI thread share the request queue's mutex. Only one worker
// needs to wake the UI, even when more requests finish during a retry.
class AsyncReplyNotifier {
 public:
  void NotifyFromWorker(std::unique_lock<std::mutex>& lock,
                        const HWND& window, UINT message) {
    if (pending_) return;
    pending_ = true;
    while (window) {
      if (PostMessageW(window, message, 0, 0) ||
          GetLastError() == ERROR_INVALID_WINDOW_HANDLE) return;
      // Cross-thread sent messages bypass the posted-message queue quota.
      // SendNotifyMessage does not wait for the UI thread to run the handler.
      if (SendNotifyMessageW(window, message, 0, 0) ||
          GetLastError() == ERROR_INVALID_WINDOW_HANDLE) return;
      lock.unlock();
      Sleep(50);
      lock.lock();
    }
  }

  void BeginDrainLocked() { pending_ = false; }

 private:
  bool pending_ = false;
};
