#include "flutter_window.h"

#include <optional>

#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include "flutter/generated_plugin_registrant.h"
#include "resource.h"

namespace {

void ApplyTitleBarTheme(HWND hwnd, bool is_dark) {
  HMODULE dwmapi = LoadLibraryW(L"dwmapi.dll");
  if (!dwmapi) return;

  using DwmSetWindowAttributeFn =
      HRESULT(WINAPI*)(HWND, DWORD, LPCVOID, DWORD);
  auto set_attr = reinterpret_cast<DwmSetWindowAttributeFn>(
      GetProcAddress(dwmapi, "DwmSetWindowAttribute"));
  if (set_attr) {
    // DWMWA_USE_IMMERSIVE_DARK_MODE (20)
    const BOOL dark_mode = is_dark ? TRUE : FALSE;
    set_attr(hwnd, 20, &dark_mode, sizeof(dark_mode));

    // Windows 11+: DWMWA_CAPTION_COLOR (35) and DWMWA_TEXT_COLOR (36)
    const COLORREF caption_color =
        is_dark ? RGB(0x00, 0x00, 0x00) : RGB(0xE3, 0xF0, 0xFF);
    const COLORREF text_color =
        is_dark ? RGB(0xFF, 0xFF, 0xFF) : RGB(0x0A, 0x25, 0x40);
    set_attr(hwnd, 35, &caption_color, sizeof(caption_color));
    set_attr(hwnd, 36, &text_color, sizeof(text_color));
  }
  FreeLibrary(dwmapi);
}

}  // namespace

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
  ApplyTitleBarTheme(GetHandle(), true);

  auto icon_channel =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "nozomi/window_icon",
          &flutter::StandardMethodCodec::GetInstance());
  icon_channel->SetMethodCallHandler(
      [hwnd = GetHandle()](
          const flutter::MethodCall<flutter::EncodableValue>& call,
          std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
              result) {
        if (call.method_name() == "setDarkIcon") {
          bool is_dark = true;
          if (const auto* arg = std::get_if<bool>(call.arguments())) {
            is_dark = *arg;
          }
          const int icon_id = is_dark ? IDI_APP_ICON : IDI_APP_ICON_LIGHT;
          HINSTANCE instance = GetModuleHandle(nullptr);
          HICON big_icon = static_cast<HICON>(LoadImage(
              instance, MAKEINTRESOURCE(icon_id), IMAGE_ICON,
              GetSystemMetrics(SM_CXICON), GetSystemMetrics(SM_CYICON), 0));
          HICON small_icon = static_cast<HICON>(LoadImage(
              instance, MAKEINTRESOURCE(icon_id), IMAGE_ICON,
              GetSystemMetrics(SM_CXSMICON), GetSystemMetrics(SM_CYSMICON), 0));
          if (big_icon) {
            SendMessage(hwnd, WM_SETICON, ICON_BIG,
                        reinterpret_cast<LPARAM>(big_icon));
          }
          if (small_icon) {
            SendMessage(hwnd, WM_SETICON, ICON_SMALL,
                        reinterpret_cast<LPARAM>(small_icon));
          }
          ApplyTitleBarTheme(hwnd, is_dark);
          result->Success();
        } else {
          result->NotImplemented();
        }
      });

  smtc_helper_ = std::make_unique<SmtcHelper>();
  smtc_helper_->Initialize(GetHandle(),
                           flutter_controller_->engine()->messenger());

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
  if (smtc_helper_) {
    smtc_helper_->Shutdown();
    smtc_helper_.reset();
  }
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
    case SmtcHelper::kSmtcButtonMessage:
      if (smtc_helper_) {
        smtc_helper_->HandleButtonMessage(wparam);
      }
      return 0;
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
