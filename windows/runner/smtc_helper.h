#ifndef RUNNER_SMTC_HELPER_H_
#define RUNNER_SMTC_HELPER_H_

#include <windows.h>

#include <cstdint>
#include <memory>
#include <string>
#include <vector>

namespace flutter {
class BinaryMessenger;
template <typename T>
class MethodChannel;
class EncodableValue;
}  // namespace flutter

// Manages Windows System Media Transport Controls (SMTC) so the Windows media
// notification flyout stays synced with the active track, artwork, and controls.
class SmtcHelper {
 public:
  static constexpr UINT kSmtcButtonMessage = WM_APP + 42;

  SmtcHelper();
  ~SmtcHelper();

  bool Initialize(HWND hwnd, flutter::BinaryMessenger* messenger);
  void Shutdown();
  void HandleButtonMessage(WPARAM wparam);

 private:
  struct Impl;
  std::unique_ptr<Impl> impl_;
};

#endif  // RUNNER_SMTC_HELPER_H_
