#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <initguid.h>
#include <knownfolders.h>
#include <propkey.h>
#include <propvarutil.h>
#include <shlobj.h>
#include <shobjidl.h>
#include <windows.h>

#include "flutter_window.h"
#include "utils.h"

namespace {

constexpr wchar_t kNozomiAumid[] = L"Nozomi.MusicPlayer";

void EnsureStartMenuShortcutWithAumid(const wchar_t* exe_path) {
  PWSTR programs_path = nullptr;
  if (FAILED(::SHGetKnownFolderPath(FOLDERID_Programs, 0, nullptr,
                                    &programs_path)) ||
      !programs_path) {
    return;
  }

  std::wstring lnk_path(programs_path);
  ::CoTaskMemFree(programs_path);
  lnk_path += L"\\Nozomi.lnk";

  IShellLinkW* shell_link = nullptr;
  if (FAILED(::CoCreateInstance(CLSID_ShellLink, nullptr, CLSCTX_INPROC_SERVER,
                                IID_PPV_ARGS(&shell_link))) ||
      !shell_link) {
    return;
  }

  shell_link->SetPath(exe_path);
  shell_link->SetIconLocation(exe_path, 0);
  shell_link->SetDescription(L"Nozomi");

  IPropertyStore* prop_store = nullptr;
  if (SUCCEEDED(shell_link->QueryInterface(IID_PPV_ARGS(&prop_store))) &&
      prop_store) {
    PROPVARIANT pv;
    ::PropVariantInit(&pv);
    pv.vt = VT_LPWSTR;
    pv.pwszVal = const_cast<LPWSTR>(kNozomiAumid);
    prop_store->SetValue(PKEY_AppUserModel_ID, pv);
    prop_store->Commit();
    prop_store->Release();
  }

  IPersistFile* persist_file = nullptr;
  if (SUCCEEDED(shell_link->QueryInterface(IID_PPV_ARGS(&persist_file))) &&
      persist_file) {
    persist_file->Save(lnk_path.c_str(), TRUE);
    persist_file->Release();
  }

  shell_link->Release();
}

void RegisterAppUserModelId() {
  ::SetCurrentProcessExplicitAppUserModelID(kNozomiAumid);

  wchar_t exe_path[MAX_PATH] = {};
  const DWORD len = ::GetModuleFileNameW(nullptr, exe_path, MAX_PATH);

  HKEY key = nullptr;
  if (::RegCreateKeyExW(
          HKEY_CURRENT_USER,
          L"Software\\Classes\\AppUserModelId\\Nozomi.MusicPlayer", 0, nullptr,
          REG_OPTION_NON_VOLATILE, KEY_SET_VALUE, nullptr, &key,
          nullptr) == ERROR_SUCCESS) {
    constexpr wchar_t kDisplayName[] = L"Nozomi";
    ::RegSetValueExW(key, L"DisplayName", 0, REG_SZ,
                     reinterpret_cast<const BYTE*>(kDisplayName),
                     sizeof(kDisplayName));
    if (len > 0 && len < MAX_PATH) {
      ::RegSetValueExW(key, L"IconUri", 0, REG_SZ,
                       reinterpret_cast<const BYTE*>(exe_path),
                       (len + 1) * sizeof(wchar_t));
    }
    ::RegCloseKey(key);
  }

  if (len > 0 && len < MAX_PATH) {
    EnsureStartMenuShortcutWithAumid(exe_path);
  }
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  // Register explicit AppUserModelID + Start Menu shortcut so Windows 11 SMTC
  // shows "Nozomi" and its app icon instead of "Unknown app".
  RegisterAppUserModelId();

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 720);
  if (!window.Create(L"Nozomi", origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  return EXIT_SUCCESS;
}
