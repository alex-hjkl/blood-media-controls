#define NOMINMAX
#include <windows.h>
#include <roapi.h>
#include <systemmediatransportcontrolsinterop.h>
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Media.h>
#include <winrt/Windows.Storage.Streams.h>
#include <string_view>
#include "bridge.hpp"

namespace {
using namespace winrt;
using namespace Windows::Media;
using Windows::Foundation::TimeSpan;
using Windows::Storage::Streams::RandomAccessStreamReference;
using Button = SystemMediaTransportControlsButton;
using Controls = SystemMediaTransportControls;
constexpr wchar_t owner[] = L"Blood.Media.Controls.Owner";

struct Events {
    Inbox inbox;
    handle ready{CreateEventW(nullptr, FALSE, FALSE, nullptr)};
    void send(Key key, double x = 0) {
        inbox.push(key, x);
        SetEvent(ready.get());
    }
};

struct Session {
    bool initialized = false, owned = false, claimed = false;
    HWND hwnd = nullptr;
    std::shared_ptr<Events> events = std::make_shared<Events>();
    Controls controls{nullptr};
    event_token buttons{}, position{}, rate{}, shuffle{}, repeat{};

    ~Session() {
        events->inbox.close();
        if (controls) {
            controls.ButtonPressed(buttons);
            controls.PlaybackPositionChangeRequested(position);
            controls.PlaybackRateChangeRequested(rate);
            controls.ShuffleEnabledChangeRequested(shuffle);
            controls.AutoRepeatModeChangeRequested(repeat);
            try {
                controls.IsEnabled(false);
                auto display = controls.DisplayUpdater();
                display.ClearAll();
                display.Update();
            } catch (...) {} // The host window or the shell may already be gone.
            controls = nullptr;
        }
        if (claimed && GetPropW(hwnd, owner) == this) RemovePropW(hwnd, owner);
        if (owned && IsWindow(hwnd)) DestroyWindow(hwnd);
        if (initialized) RoUninitialize();
    }

    void subscribe() {
        auto q = events;
        buttons = controls.ButtonPressed([q](auto const &, auto const &args) {
            switch (args.Button()) {
                case Button::Play: q->send(Play); break;
                case Button::Pause: q->send(Pause); break;
                case Button::Stop: q->send(Stop); break;
                case Button::Next: q->send(Next); break;
                case Button::Previous: q->send(Previous); break;
                case Button::FastForward: q->send(FastForward, 1); break;
                case Button::Rewind: q->send(Rewind, 1); break;
                case Button::Record: q->send(Record); break;
                case Button::ChannelUp: q->send(ChannelUp); break;
                case Button::ChannelDown: q->send(ChannelDown); break;
                default: break;
            }
        });
        position = controls.PlaybackPositionChangeRequested([q](auto const &, auto const &a) {
            q->send(Position, a.RequestedPlaybackPosition().count() / 10.0);
        });
        rate = controls.PlaybackRateChangeRequested([q](auto const &, auto const &a) {
            q->send(Rate, a.RequestedPlaybackRate());
        });
        shuffle = controls.ShuffleEnabledChangeRequested([q](auto const &, auto const &a) {
            q->send(Shuffle, a.RequestedShuffleEnabled());
        });
        repeat = controls.AutoRepeatModeChangeRequested([q](auto const &, auto const &a) {
            q->send(Repeat, static_cast<int>(a.RequestedAutoRepeatMode()));
        });
    }
};

hstring text(const uint8_t *p, size_t n) {
    return n ? to_hstring(std::string_view(reinterpret_cast<const char *>(p), n)) : hstring{};
}
}

uintptr_t bmc_create(uint64_t window) {
    try {
        auto s = std::make_unique<Session>();
        if (!s->events->ready) return 0;
        HRESULT hr = RoInitialize(RO_INIT_MULTITHREADED);
        if (hr != RPC_E_CHANGED_MODE) { check_hresult(hr); s->initialized = true; }
        s->owned = !window;
        s->hwnd = window ? reinterpret_cast<HWND>(window) :
            CreateWindowExW(0, L"STATIC", L"Blood", WS_OVERLAPPEDWINDOW, 0, 0, 0, 0,
                            nullptr, nullptr, GetModuleHandleW(nullptr), nullptr);
        if (!s->hwnd || GetWindowThreadProcessId(s->hwnd, nullptr) != GetCurrentThreadId() ||
            GetPropW(s->hwnd, owner) || !SetPropW(s->hwnd, owner, s.get())) return 0;
        s->claimed = true;
        auto factory = get_activation_factory<Controls, ISystemMediaTransportControlsInterop>();
        check_hresult(factory->GetForWindow(s->hwnd, guid_of<Controls>(), put_abi(s->controls)));
        s->subscribe();
        return reinterpret_cast<uintptr_t>(s.release());
    } catch (...) { return 0; }
}

void bmc_destroy(uintptr_t h) { delete reinterpret_cast<Session *>(h); }

int bmc_publish(uintptr_t h, const Snapshot *v,
                const uint8_t *title, size_t nt, const uint8_t *artist, size_t na,
                const uint8_t *album, size_t nb, const uint8_t *art, size_t nu) {
    try {
        auto s = reinterpret_cast<Session *>(h);
        auto &c = s->controls;
        if (GetPropW(s->hwnd, owner) != s) return E_HANDLE;
        c.IsPlayEnabled(v->allows(Play));
        c.IsPauseEnabled(v->allows(Pause));
        c.IsStopEnabled(v->allows(Stop));
        c.IsNextEnabled(v->allows(Next));
        c.IsPreviousEnabled(v->allows(Previous));
        c.IsFastForwardEnabled(v->allows(FastForward));
        c.IsRewindEnabled(v->allows(Rewind));
        c.IsRecordEnabled(v->allows(Record));
        c.IsChannelUpEnabled(v->allows(ChannelUp));
        c.IsChannelDownEnabled(v->allows(ChannelDown));
        c.AutoRepeatMode(static_cast<MediaPlaybackAutoRepeatMode>(v->repeat));
        c.ShuffleEnabled(v->shuffle);
        c.PlaybackRate(v->rate);
        auto display = c.DisplayUpdater();
        display.ClearAll();
        if (v->present) {
            display.Type(MediaPlaybackType::Music);
            auto music = display.MusicProperties();
            music.Title(text(title, nt));
            music.Artist(text(artist, na));
            music.AlbumTitle(text(album, nb));
            if (nu) display.Thumbnail(RandomAccessStreamReference::CreateFromUri(
                Windows::Foundation::Uri(text(art, nu))));
        }
        display.Update();
        SystemMediaTransportControlsTimelineProperties t;
        TimeSpan pos{v->position * 10};
        TimeSpan end{(v->duration ? v->duration : v->position) * 10};
        t.StartTime(TimeSpan{0});
        t.EndTime(end);
        t.MinSeekTime(v->allows(Position) ? TimeSpan{0} : pos);
        t.MaxSeekTime(v->allows(Position) ? end : pos);
        t.Position(pos);
        c.UpdateTimelineProperties(t);
        c.PlaybackStatus(v->playback == 2 ? MediaPlaybackStatus::Playing :
            v->playback == 1 ? MediaPlaybackStatus::Paused : MediaPlaybackStatus::Stopped);
        s->events->inbox.update(*v);
        c.IsEnabled(true);
        return 0;
    } catch (...) { return winrt::to_hresult().value; }
}

int bmc_next(uintptr_t h, uint32_t ms, double *value) {
    auto s = reinterpret_cast<Session *>(h);
    auto end = GetTickCount64() + ms;
    HANDLE ready = s->events->ready.get();
    for (;;) {
        if (GetPropW(s->hwnd, owner) != s) return E_HANDLE;
        int key = s->events->inbox.pop(value);
        auto now = GetTickCount64();
        if (key || now >= end) return key;
        auto result = MsgWaitForMultipleObjectsEx(1, &ready, static_cast<DWORD>(end - now),
                                                   QS_ALLINPUT, MWMO_INPUTAVAILABLE);
        if (result == WAIT_FAILED) return E_FAIL;
        if (result == WAIT_TIMEOUT) return 0;
        if (result == WAIT_OBJECT_0 + 1) {
            MSG msg;
            if (PeekMessageW(&msg, nullptr, 0, 0, PM_REMOVE)) {
                if (msg.message == WM_QUIT) { PostQuitMessage(static_cast<int>(msg.wParam)); return E_ABORT; }
                TranslateMessage(&msg);
                DispatchMessageW(&msg);
            }
        }
    }
}
