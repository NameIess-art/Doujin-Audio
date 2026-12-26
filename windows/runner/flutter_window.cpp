#include "flutter_window.h"

#include <optional>

#include "flutter/generated_plugin_registrant.h"
#include "utils.h"

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  restoring_startup_placement_ = true;
  const auto startup_placement =
      DesktopIntegration::RestoreStartupPlacement(GetHandle());
  restoring_startup_placement_ = false;

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  desktop_ = std::make_unique<DesktopIntegration>(
      GetHandle(), flutter_controller_->engine()->messenger(),
      startup_placement);
  SetChildContent(flutter_controller_->view()->GetNativeWindow());
  desktop_->AttachContent(flutter_controller_->view()->GetNativeWindow());
  if (pending_activation_) {
    desktop_->Activate(pending_activation_show_);
    pending_activation_ = false;
    pending_activation_show_ = false;
  }
  if (pending_exit_) {
    pending_exit_ = false;
    desktop_->HandleMessage(DesktopIntegration::kExit, 0, 0);
  }

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    if (!HasCommandLineFlag(L"--background")) {
      if (desktop_) desktop_->OnFirstFrame(true);
    } else if (desktop_) {
      desktop_->OnFirstFrame(false);
    }
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  destroying_ = true;
  desktop_.reset();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Use the full client area even before the Flutter engine and its desktop
  // integration exist, so the initial swap chain has the correct dimensions.
  if (!desktop_ && message == WM_NCCALCSIZE) return 0;
  if (desktop_ && message != WM_DPICHANGED) {
    if (auto handled = desktop_->HandleMessage(message,wparam,lparam)) return *handled;
  } else if (message == DesktopIntegration::kActivate) {
    if (destroying_) return 0;
    pending_activation_ = true;
    if (wparam == 0) pending_activation_show_ = true;
    return DesktopIntegration::kActivateAccepted;
  } else if (message == DesktopIntegration::kExit) {
    if (!destroying_) pending_exit_ = true;
    return 0;
  }
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_DPICHANGED: {
      if (restoring_startup_placement_) {
        return 0;
      }
      if (desktop_ && desktop_->IsFloatingPlayer()) {
        if (auto handled = desktop_->HandleMessage(message, wparam, lparam)) {
          return *handled;
        }
      }
      const auto result = Win32Window::MessageHandler(hwnd, message, wparam, lparam);
      if (desktop_) desktop_->HandleMessage(message, wparam, lparam);
      return result;
    }
    case WM_SIZE:
      if (wparam != SIZE_MINIMIZED && desktop_ &&
          desktop_->LayoutFloatingContent()) {
        return 0;
      }
      break;
    case WM_FONTCHANGE:
      if (flutter_controller_ && flutter_controller_->engine()) {
        flutter_controller_->engine()->ReloadSystemFonts();
      }
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
