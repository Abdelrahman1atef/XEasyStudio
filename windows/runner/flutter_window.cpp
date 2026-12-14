#include "flutter_window.h"

#include <flutter/standard_method_codec.h>

#include <optional>
#include <string>

#include "child_processes.h"
#include "flutter/generated_plugin_registrant.h"

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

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
  shell_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "xeasy_studio/shell",
          &flutter::StandardMethodCodec::GetInstance());
  shell_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        // long terminal command ended while Studio was in the background).
        if (call.method_name() == "flash") {
          HWND window = GetHandle();
          if (window == nullptr || GetForegroundWindow() == window) {
            result->Success(flutter::EncodableValue(false));
            return;
          }
          FLASHWINFO info{};
          info.cbSize = sizeof(info);
          info.hwnd = window;
          info.dwFlags = FLASHW_ALL | FLASHW_TIMERNOFG;
          info.uCount = 0;
          info.dwTimeout = 0;
          FlashWindowEx(&info);
          result->Success(flutter::EncodableValue(true));
          return;
        }
        if (call.method_name() == "start") {
          const auto* list =
              std::get_if<flutter::EncodableList>(call.arguments());
          if (list == nullptr || list->empty()) {
            result->Error("bad_arguments", "start takes [exe, args...].");
            return;
          }
          std::vector<std::string> argv;
          for (const auto& value : *list) {
            const auto* text = std::get_if<std::string>(&value);
            if (text == nullptr) {
              result->Error("bad_arguments", "start takes strings.");
              return;
            }
            argv.push_back(*text);
          }
          result->Success(flutter::EncodableValue(StartOutsideApp(argv)));
          return;
        }
        if (call.method_name() != "open") {
          result->NotImplemented();
          return;
        }
        const auto* target = std::get_if<std::string>(call.arguments());
        if (target == nullptr) {
          result->Error("bad_arguments", "open takes a path or URL.");
          return;
        }
        result->Success(flutter::EncodableValue(OpenOutsideApp(*target)));
      });
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  shell_channel_ = nullptr;
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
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
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
