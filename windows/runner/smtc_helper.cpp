#include "smtc_helper.h"

#include <SystemMediaTransportControlsInterop.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <roapi.h>
#include <shcore.h>
#include <shlwapi.h>
#include <windows.media.h>
#include <windows.storage.streams.h>
#include <wrl/client.h>
#include <wrl/event.h>
#include <wrl/wrappers/corewrappers.h>

#include <fstream>
#include <iterator>
#include <utility>

namespace {

using ABI::Windows::Foundation::ITypedEventHandler;
using ABI::Windows::Media::IMusicDisplayProperties;
using ABI::Windows::Media::ISystemMediaTransportControls;
using ABI::Windows::Media::ISystemMediaTransportControlsButtonPressedEventArgs;
using ABI::Windows::Media::ISystemMediaTransportControlsDisplayUpdater;
using ABI::Windows::Media::MediaPlaybackStatus_Paused;
using ABI::Windows::Media::MediaPlaybackStatus_Playing;
using ABI::Windows::Media::MediaPlaybackStatus_Stopped;
using ABI::Windows::Media::MediaPlaybackType_Music;
using ABI::Windows::Media::SystemMediaTransportControls;
using ABI::Windows::Media::SystemMediaTransportControlsButton;
using ABI::Windows::Media::SystemMediaTransportControlsButton_Next;
using ABI::Windows::Media::SystemMediaTransportControlsButton_Pause;
using ABI::Windows::Media::SystemMediaTransportControlsButton_Play;
using ABI::Windows::Media::SystemMediaTransportControlsButton_Previous;
using ABI::Windows::Media::SystemMediaTransportControlsButtonPressedEventArgs;
using ABI::Windows::Storage::Streams::IRandomAccessStream;
using ABI::Windows::Storage::Streams::IRandomAccessStreamReference;
using ABI::Windows::Storage::Streams::IRandomAccessStreamReferenceStatics;
using Microsoft::WRL::Callback;
using Microsoft::WRL::ComPtr;
using Microsoft::WRL::Wrappers::HStringReference;

std::wstring Utf8ToWide(const std::string& utf8) {
  if (utf8.empty()) return {};
  const int needed = MultiByteToWideChar(
      CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()), nullptr, 0);
  if (needed <= 0) return {};
  std::wstring wide(static_cast<size_t>(needed), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()),
                      wide.data(), needed);
  return wide;
}

ComPtr<IRandomAccessStreamReference> CreateThumbnailFromBytes(
    const std::vector<uint8_t>& bytes) {
  if (bytes.empty()) return nullptr;

  ComPtr<IStream> mem_stream;
  mem_stream.Attach(SHCreateMemStream(
      bytes.data(), static_cast<UINT>(bytes.size())));
  if (!mem_stream) return nullptr;

  ComPtr<IRandomAccessStream> ras;
  HRESULT hr = CreateRandomAccessStreamOverStream(
      mem_stream.Get(), BSOS_DEFAULT, IID_PPV_ARGS(&ras));
  if (FAILED(hr) || !ras) return nullptr;

  ComPtr<IRandomAccessStreamReferenceStatics> statics;
  hr = RoGetActivationFactory(
      HStringReference(
          RuntimeClass_Windows_Storage_Streams_RandomAccessStreamReference)
          .Get(),
      IID_PPV_ARGS(&statics));
  if (FAILED(hr) || !statics) return nullptr;

  ComPtr<IRandomAccessStreamReference> thumb_ref;
  hr = statics->CreateFromStream(ras.Get(), &thumb_ref);
  if (FAILED(hr)) return nullptr;
  return thumb_ref;
}

std::vector<uint8_t> ReadFileBytes(const std::string& path) {
  const std::wstring wide_path = Utf8ToWide(path);
  if (wide_path.empty()) return {};
  std::ifstream file(wide_path.c_str(), std::ios::binary);
  if (!file) return {};
  return std::vector<uint8_t>(std::istreambuf_iterator<char>(file),
                              std::istreambuf_iterator<char>());
}

}  // namespace

struct SmtcHelper::Impl {
  HWND hwnd = nullptr;
  bool ro_initialized = false;
  ComPtr<ISystemMediaTransportControls> smtc;
  EventRegistrationToken button_token{};
  bool has_button_token = false;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel;

  void Update(const flutter::EncodableMap& args);
  void Clear();
};

void SmtcHelper::Impl::Update(const flutter::EncodableMap& args) {
  if (!smtc) return;

  std::string title = "Nozomi";
  std::string artist;
  bool is_playing = false;
  std::vector<uint8_t> artwork_bytes;
  std::string artwork_path;

  if (auto it = args.find(flutter::EncodableValue("title"));
      it != args.end()) {
    if (const auto* val = std::get_if<std::string>(&it->second)) {
      title = *val;
    }
  }
  if (auto it = args.find(flutter::EncodableValue("artist"));
      it != args.end()) {
    if (const auto* val = std::get_if<std::string>(&it->second)) {
      artist = *val;
    }
  }
  if (auto it = args.find(flutter::EncodableValue("isPlaying"));
      it != args.end()) {
    if (const auto* val = std::get_if<bool>(&it->second)) {
      is_playing = *val;
    }
  }
  if (auto it = args.find(flutter::EncodableValue("artwork"));
      it != args.end()) {
    if (const auto* val = std::get_if<std::vector<uint8_t>>(&it->second)) {
      artwork_bytes = *val;
    }
  }
  if (artwork_bytes.empty()) {
    if (auto it = args.find(flutter::EncodableValue("artworkPath"));
        it != args.end()) {
      if (const auto* val = std::get_if<std::string>(&it->second)) {
        artwork_path = *val;
      }
    }
  }

  smtc->put_IsEnabled(TRUE);
  smtc->put_PlaybackStatus(is_playing ? MediaPlaybackStatus_Playing
                                      : MediaPlaybackStatus_Paused);

  ComPtr<ISystemMediaTransportControlsDisplayUpdater> updater;
  if (FAILED(smtc->get_DisplayUpdater(&updater)) || !updater) return;

  updater->put_Type(MediaPlaybackType_Music);

  ComPtr<IMusicDisplayProperties> music_props;
  if (SUCCEEDED(updater->get_MusicProperties(&music_props)) && music_props) {
    const std::wstring wide_title = Utf8ToWide(title);
    const std::wstring wide_artist = Utf8ToWide(artist);
    music_props->put_Title(HStringReference(wide_title.c_str()).Get());
    music_props->put_Artist(HStringReference(wide_artist.c_str()).Get());
  }

  if (artwork_bytes.empty() && !artwork_path.empty()) {
    artwork_bytes = ReadFileBytes(artwork_path);
  }
  ComPtr<IRandomAccessStreamReference> thumb =
      CreateThumbnailFromBytes(artwork_bytes);
  updater->put_Thumbnail(thumb.Get());
  updater->Update();
}

void SmtcHelper::Impl::Clear() {
  if (!smtc) return;
  smtc->put_PlaybackStatus(MediaPlaybackStatus_Stopped);
  ComPtr<ISystemMediaTransportControlsDisplayUpdater> updater;
  if (SUCCEEDED(smtc->get_DisplayUpdater(&updater)) && updater) {
    updater->ClearAll();
    updater->Update();
  }
}

SmtcHelper::SmtcHelper() : impl_(std::make_unique<Impl>()) {}

SmtcHelper::~SmtcHelper() { Shutdown(); }

bool SmtcHelper::Initialize(HWND hwnd, flutter::BinaryMessenger* messenger) {
  impl_->hwnd = hwnd;

  const HRESULT ro_hr = RoInitialize(RO_INIT_SINGLETHREADED);
  if (SUCCEEDED(ro_hr)) {
    impl_->ro_initialized = true;
  } else if (ro_hr != RPC_E_CHANGED_MODE) {
    return false;
  }

  ComPtr<ISystemMediaTransportControlsInterop> interop;
  HRESULT hr = RoGetActivationFactory(
      HStringReference(
          RuntimeClass_Windows_Media_SystemMediaTransportControls)
          .Get(),
      IID_PPV_ARGS(&interop));
  if (FAILED(hr) || !interop) return false;

  hr = interop->GetForWindow(hwnd, IID_PPV_ARGS(&impl_->smtc));
  if (FAILED(hr) || !impl_->smtc) return false;

  impl_->smtc->put_IsEnabled(TRUE);
  impl_->smtc->put_IsPlayEnabled(TRUE);
  impl_->smtc->put_IsPauseEnabled(TRUE);
  impl_->smtc->put_IsNextEnabled(TRUE);
  impl_->smtc->put_IsPreviousEnabled(TRUE);

  auto button_cb = Callback<ITypedEventHandler<
      SystemMediaTransportControls*,
      SystemMediaTransportControlsButtonPressedEventArgs*>>(
      [hwnd](ISystemMediaTransportControls*,
             ISystemMediaTransportControlsButtonPressedEventArgs* args)
          -> HRESULT {
        if (!args) return S_OK;
        SystemMediaTransportControlsButton button{};
        if (SUCCEEDED(args->get_Button(&button))) {
          PostMessage(hwnd, kSmtcButtonMessage, static_cast<WPARAM>(button), 0);
        }
        return S_OK;
      });

  if (SUCCEEDED(impl_->smtc->add_ButtonPressed(button_cb.Get(),
                                               &impl_->button_token))) {
    impl_->has_button_token = true;
  }

  impl_->channel =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          messenger, "nozomi/media_notification",
          &flutter::StandardMethodCodec::GetInstance());

  impl_->channel->SetMethodCallHandler(
      [impl = impl_.get()](
          const flutter::MethodCall<flutter::EncodableValue>& call,
          std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
              result) {
        if (call.method_name() == "update") {
          if (const auto* map =
                  std::get_if<flutter::EncodableMap>(call.arguments())) {
            impl->Update(*map);
          }
          result->Success();
        } else if (call.method_name() == "clear") {
          impl->Clear();
          result->Success();
        } else {
          result->NotImplemented();
        }
      });

  return true;
}

void SmtcHelper::HandleButtonMessage(WPARAM wparam) {
  if (!impl_ || !impl_->channel) return;
  const auto button = static_cast<SystemMediaTransportControlsButton>(wparam);
  switch (button) {
    case SystemMediaTransportControlsButton_Play:
      impl_->channel->InvokeMethod("play", nullptr);
      break;
    case SystemMediaTransportControlsButton_Pause:
      impl_->channel->InvokeMethod("pause", nullptr);
      break;
    case SystemMediaTransportControlsButton_Next:
      impl_->channel->InvokeMethod("next", nullptr);
      break;
    case SystemMediaTransportControlsButton_Previous:
      impl_->channel->InvokeMethod("previous", nullptr);
      break;
    default:
      break;
  }
}

void SmtcHelper::Shutdown() {
  if (!impl_) return;
  if (impl_->smtc && impl_->has_button_token) {
    impl_->smtc->remove_ButtonPressed(impl_->button_token);
    impl_->has_button_token = false;
  }
  impl_->smtc.Reset();
  impl_->channel.reset();
  if (impl_->ro_initialized) {
    RoUninitialize();
    impl_->ro_initialized = false;
  }
}
