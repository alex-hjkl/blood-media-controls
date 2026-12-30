#define COBJMACROS
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <roapi.h>
#include <shlwapi.h>
#include <shcore.h>
#include <windows.foundation.h>
#include <windows.media.h>
#include <windows.storage.streams.h>
#include <systemmediatransportcontrolsinterop.h>
#include "bridge.h"
#include <stdlib.h>

// Use the SDK's typed WinRT interfaces. Blood accepts only C and Objective-C
// sources in fetched packages.
#define MEDIA(T) __x_ABI_CWindows_CMedia_C##T
#define STREAM(T) __x_ABI_CWindows_CStorage_CStreams_C##T
#define FOUNDATION(T) __x_ABI_CWindows_CFoundation_C##T
#include "ids.h"
#define HANDLER(T) __FITypedEventHandler_2_Windows__CMedia__CSystemMediaTransportControls_Windows__CMedia__C##T
#define DROP(p) do { if (p) (p)->lpVtbl->Release(p); } while (0)
#define CHECK(expr) do { hr = (expr); if (FAILED(hr)) goto done; } while (0)

typedef MEDIA(ISystemMediaTransportControls) Controls;
typedef MEDIA(ISystemMediaTransportControls2) Extended;
typedef FOUNDATION(TimeSpan) Span;
static const WCHAR owner[] = L"Blood.Media.Controls.Owner";

// Each delegate holds a reference to the same inbox. No callback can reach
// the HWND, COM apartment or session object after teardown starts.
typedef struct {
    LONG refs;
    SRWLOCK lock;
    HANDLE ready;
    Inbox queue;
} Events;

static void release_events(Events *q) {
    if (InterlockedDecrement(&q->refs) == 0) {
        if (q->ready) CloseHandle(q->ready);
        free(q);
    }
}

static HRESULT enqueue(Events *q, Key key, double x) {
    AcquireSRWLockExclusive(&q->lock);
    push(&q->queue, key, x);
    ReleaseSRWLockExclusive(&q->lock);
    SetEvent(q->ready);
    return S_OK;
}

static HRESULT button(Events *q, MEDIA(ISystemMediaTransportControlsButtonPressedEventArgs) *a) {
    MEDIA(SystemMediaTransportControlsButton) b;
    HRESULT hr = a->lpVtbl->get_Button(a, &b);
    if (FAILED(hr)) return hr;
    static const Key keys[] = {Play, Pause, Stop, Record, FastForward, Rewind, Next, Previous, ChannelUp, ChannelDown};
    if ((unsigned)b >= ARRAYSIZE(keys)) return S_OK;
    return enqueue(q, keys[b], 1);
}
static HRESULT position(Events *q, MEDIA(IPlaybackPositionChangeRequestedEventArgs) *a) {
    Span x;
    HRESULT hr = a->lpVtbl->get_RequestedPlaybackPosition(a, &x);
    return FAILED(hr) ? hr : enqueue(q, Position, x.Duration / 10.0);
}
static HRESULT rate(Events *q, MEDIA(IPlaybackRateChangeRequestedEventArgs) *a) {
    double x;
    HRESULT hr = a->lpVtbl->get_RequestedPlaybackRate(a, &x);
    return FAILED(hr) ? hr : enqueue(q, Rate, x);
}
static HRESULT shuffle(Events *q, MEDIA(IShuffleEnabledChangeRequestedEventArgs) *a) {
    boolean x;
    HRESULT hr = a->lpVtbl->get_RequestedShuffleEnabled(a, &x);
    return FAILED(hr) ? hr : enqueue(q, Shuffle, x);
}
static HRESULT repeat(Events *q, MEDIA(IAutoRepeatModeChangeRequestedEventArgs) *a) {
    MEDIA(MediaPlaybackAutoRepeatMode) x;
    HRESULT hr = a->lpVtbl->get_RequestedAutoRepeatMode(a, &x);
    return FAILED(hr) ? hr : enqueue(q, Repeat, x);
}

// Generate five type-correct COM delegates without casting function pointers.
#define DELEGATE(name, Args, Source, EventName) \
    typedef HANDLER(Args) name##Interface; \
    typedef struct { name##Interface iface; LONG refs; Events *q; } name##Handler; \
    static ULONG STDMETHODCALLTYPE name##Add(name##Interface *p) { \
        return InterlockedIncrement(&((name##Handler *)p)->refs); \
    } \
    static ULONG STDMETHODCALLTYPE name##Release(name##Interface *p) { \
        name##Handler *h = (name##Handler *)p; \
        ULONG refs = InterlockedDecrement(&h->refs); \
        if (!refs) { release_events(h->q); free(h); } \
        return refs; \
    } \
    static HRESULT STDMETHODCALLTYPE name##Query(name##Interface *p, REFIID iid, void **out) { \
        if (!out) return E_POINTER; \
        *out = NULL; \
        if (!IsEqualIID(iid, &IID_IUnknown) && !IsEqualIID(iid, &IID_IAgileObject) && \
            !IsEqualIID(iid, &id_##name)) return E_NOINTERFACE; \
        name##Add(p); *out = p; return S_OK; \
    } \
    static HRESULT STDMETHODCALLTYPE name##Invoke(name##Interface *p, Controls *sender, MEDIA(I##Args) *a) { \
        (void)sender; return name(((name##Handler *)p)->q, a); \
    } \
    static HRESULT name##Subscribe(Source *source, Events *q, EventRegistrationToken *token) { \
        static HANDLER(Args##Vtbl) table = { name##Query, name##Add, name##Release, name##Invoke }; \
        name##Handler *h = calloc(1, sizeof(*h)); \
        if (!h) return E_OUTOFMEMORY; \
        h->iface.lpVtbl = &table; h->refs = 1; h->q = q; InterlockedIncrement(&q->refs); \
        HRESULT hr = source->lpVtbl->add_##EventName(source, &h->iface, token); \
        name##Release(&h->iface); return hr; \
    }
// Keep each subscription and its matching revocation in the same list.
#define SUBSCRIPTIONS(X) \
    X(button, SystemMediaTransportControlsButtonPressedEventArgs, Controls, c, ButtonPressed) \
    X(position, PlaybackPositionChangeRequestedEventArgs, Extended, ext, PlaybackPositionChangeRequested) \
    X(rate, PlaybackRateChangeRequestedEventArgs, Extended, ext, PlaybackRateChangeRequested) \
    X(shuffle, ShuffleEnabledChangeRequestedEventArgs, Extended, ext, ShuffleEnabledChangeRequested) \
    X(repeat, AutoRepeatModeChangeRequestedEventArgs, Extended, ext, AutoRepeatModeChangeRequested)

#define DECLARE(name, args, type, field, event) DELEGATE(name, args, type, event)
SUBSCRIPTIONS(DECLARE)
#undef DECLARE

#define SLOT(name, args, type, field, event) name##Slot,
enum { SUBSCRIPTIONS(SLOT) slotCount };
#undef SLOT

typedef struct {
    bool initialized, owned, claimed;
    HWND hwnd;
    Controls *c;
    Extended *ext;
    Events *events;
    EventRegistrationToken tokens[slotCount];
    unsigned subscribed;
} Session;

static HRESULT factory(const WCHAR *name, REFIID iid, void **out) {
    HSTRING id = NULL;
    HRESULT hr = WindowsCreateString(name, (UINT32)wcslen(name), &id);
    if (SUCCEEDED(hr)) hr = RoGetActivationFactory(id, iid, out);
    WindowsDeleteString(id);
    return hr;
}

void bmc_destroy(uintptr_t handle) {
    Session *s = (Session *)handle;
    Events *q = s->events;
    if (q) {
        AcquireSRWLockExclusive(&q->lock);
        q->queue.closed = true;
        ReleaseSRWLockExclusive(&q->lock);
    }
    Controls *c = s->c;
    Extended *e = s->ext;
#define REVOKE(name, args, type, field, event) \
    if (s->subscribed > name##Slot) s->field->lpVtbl->remove_##event(s->field, s->tokens[name##Slot]);
    SUBSCRIPTIONS(REVOKE)
#undef REVOKE
    if (c && s->subscribed == slotCount) {
        c->lpVtbl->put_IsEnabled(c, false);
        MEDIA(ISystemMediaTransportControlsDisplayUpdater) *d = NULL;
        if (SUCCEEDED(c->lpVtbl->get_DisplayUpdater(c, &d))) {
            d->lpVtbl->ClearAll(d);
            d->lpVtbl->Update(d);
            DROP(d);
        }
    }
    DROP(e);
    DROP(c);
    if (q) release_events(q);
    if (s->claimed && GetPropW(s->hwnd, owner) == s) RemovePropW(s->hwnd, owner);
    if (s->owned && IsWindow(s->hwnd)) DestroyWindow(s->hwnd);
    if (s->initialized) RoUninitialize();
    free(s);
}

uintptr_t bmc_create(uint64_t window) {
    Session *s = calloc(1, sizeof(*s));
    if (!s) return 0;
    ISystemMediaTransportControlsInterop *interop = NULL;
    HRESULT hr = RoInitialize(RO_INIT_MULTITHREADED);
    if (hr == RPC_E_CHANGED_MODE) hr = S_OK;
    else if (SUCCEEDED(hr)) s->initialized = true;
    else goto done;
    Events *q = s->events = calloc(1, sizeof(*q));
    if (!q) { hr = E_OUTOFMEMORY; goto done; }
    q->refs = 1;
    q->ready = CreateEventW(NULL, FALSE, FALSE, NULL);
    if (!q->ready) { hr = E_FAIL; goto done; }
    s->owned = !window;
    s->hwnd = window ? (HWND)window :
        CreateWindowExW(0, L"STATIC", L"Blood", WS_OVERLAPPEDWINDOW, 0, 0, 0, 0,
                        NULL, NULL, GetModuleHandleW(NULL), NULL);
    if (!s->hwnd || GetWindowThreadProcessId(s->hwnd, NULL) != GetCurrentThreadId() ||
        GetPropW(s->hwnd, owner) || !SetPropW(s->hwnd, owner, s)) { hr = E_HANDLE; goto done; }
    s->claimed = true;
    CHECK(factory(RuntimeClass_Windows_Media_SystemMediaTransportControls,
                  &id_ISystemMediaTransportControlsInterop, (void **)&interop));
    CHECK(interop->lpVtbl->GetForWindow(interop, s->hwnd,
          &id_ISystemMediaTransportControls, (void **)&s->c));
    CHECK(s->c->lpVtbl->QueryInterface(s->c, &id_ISystemMediaTransportControls2, (void **)&s->ext));
#define SUBSCRIBE(name, args, type, field, event) \
    CHECK(name##Subscribe(s->field, q, &s->tokens[name##Slot])); \
    ++s->subscribed;
    SUBSCRIPTIONS(SUBSCRIBE)
#undef SUBSCRIBE
done:
    DROP(interop);
    if (FAILED(hr)) { bmc_destroy((uintptr_t)s); return 0; }
    return (uintptr_t)s;
}

static HRESULT text(const uint8_t *p, size_t n, HSTRING *out) {
    if (!n) { *out = NULL; return S_OK; }
    WCHAR *buf = malloc(n * sizeof(WCHAR));
    if (!buf) return E_OUTOFMEMORY;
    int count = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, (LPCCH)p, (int)n, buf, (int)n);
    HRESULT hr = count ? WindowsCreateString(buf, count, out) : E_INVALIDARG;
    free(buf);
    return hr;
}

static HRESULT artwork(MEDIA(ISystemMediaTransportControlsDisplayUpdater) *d, HSTRING url, const uint8_t *bytes, size_t count) {
    HRESULT hr;
    FOUNDATION(IUriRuntimeClassFactory) *uris = NULL;
    FOUNDATION(IUriRuntimeClass) *uri = NULL;
    STREAM(IRandomAccessStreamReferenceStatics) *streams = NULL;
    STREAM(IRandomAccessStreamReference) *ref = NULL;
    IStream *memory = NULL;
    STREAM(IRandomAccessStream) *stream = NULL;
    CHECK(factory(RuntimeClass_Windows_Storage_Streams_RandomAccessStreamReference,
                  &id_IRandomAccessStreamReferenceStatics, (void **)&streams));
    if (url) {
        CHECK(factory(RuntimeClass_Windows_Foundation_Uri, &id_IUriRuntimeClassFactory, (void **)&uris));
        CHECK(uris->lpVtbl->CreateUri(uris, url, &uri));
        CHECK(streams->lpVtbl->CreateFromUri(streams, uri, &ref));
    } else {
        memory = SHCreateMemStream(bytes, (UINT)count);
        if (!memory) { hr = E_OUTOFMEMORY; goto done; }
        CHECK(CreateRandomAccessStreamOverStream(memory, BSOS_DEFAULT, &id_IRandomAccessStream, (void **)&stream));
        CHECK(streams->lpVtbl->CreateFromStream(streams, stream, &ref));
    }
    CHECK(d->lpVtbl->put_Thumbnail(d, ref));
done:
    DROP(ref);
    DROP(stream);
    DROP(memory);
    DROP(streams);
    DROP(uri);
    DROP(uris);
    return hr;
}

static HRESULT timeline(Extended *e, const Snapshot *v) {
    HRESULT hr;
    HSTRING id = NULL;
    IInspectable *obj = NULL;
    MEDIA(ISystemMediaTransportControlsTimelineProperties) *t = NULL;
    const WCHAR *name = RuntimeClass_Windows_Media_SystemMediaTransportControlsTimelineProperties;
    Span start = {0}, pos = {v->position * 10}, end = {(v->duration ? v->duration : v->position) * 10};
    CHECK(WindowsCreateString(name, (UINT32)wcslen(name), &id));
    CHECK(RoActivateInstance(id, &obj));
    CHECK(obj->lpVtbl->QueryInterface(obj, &id_ISystemMediaTransportControlsTimelineProperties, (void **)&t));
    CHECK(t->lpVtbl->put_StartTime(t, start));
    CHECK(t->lpVtbl->put_EndTime(t, end));
    CHECK(t->lpVtbl->put_MinSeekTime(t, allows(v, Position) ? start : pos));
    CHECK(t->lpVtbl->put_MaxSeekTime(t, allows(v, Position) ? end : pos));
    CHECK(t->lpVtbl->put_Position(t, pos));
    CHECK(e->lpVtbl->UpdateTimelineProperties(e, t));
done:
    DROP(t);
    DROP(obj);
    WindowsDeleteString(id);
    return hr;
}

int bmc_publish(uintptr_t h, const Snapshot *v,
                const uint8_t *title, size_t nt, const uint8_t *artist, size_t na,
                const uint8_t *album, size_t nb, const uint8_t *art, size_t nu) {
    Session *s = (Session *)h;
    if (GetPropW(s->hwnd, owner) != s) return E_HANDLE;
    Controls *c = s->c;
    Extended *e = s->ext;
    HRESULT hr;
    HSTRING title_s = NULL, artist_s = NULL, album_s = NULL, art_s = NULL;
    MEDIA(ISystemMediaTransportControlsDisplayUpdater) *d = NULL;
    MEDIA(IMusicDisplayProperties) *music = NULL;
    MEDIA(IMusicDisplayProperties2) *extra = NULL;
    const Snapshot old = s->events->queue.current;
    if (!old.rate || old.enabled != v->enabled) {
    #define ENABLE(key) CHECK(c->lpVtbl->put_Is##key##Enabled(c, allows(v, key)))
        ENABLE(Play);
        ENABLE(Pause);
        ENABLE(Stop);
        ENABLE(Next);
        ENABLE(Previous);
        ENABLE(FastForward);
        ENABLE(Rewind);
        ENABLE(Record);
        ENABLE(ChannelUp);
        ENABLE(ChannelDown);
    #undef ENABLE
    }
    if (!old.rate || old.repeat != v->repeat)
        CHECK(e->lpVtbl->put_AutoRepeatMode(e, v->repeat));
    if (!old.rate || old.shuffle != v->shuffle)
        CHECK(e->lpVtbl->put_ShuffleEnabled(e, (boolean)v->shuffle));
    if (old.rate != v->rate) CHECK(e->lpVtbl->put_PlaybackRate(e, v->rate));
    if (v->metadata_changed) {
        CHECK(c->lpVtbl->get_DisplayUpdater(c, &d));
        CHECK(d->lpVtbl->ClearAll(d));
        if (v->present) {
            CHECK(text(title, nt, &title_s));
            CHECK(text(artist, na, &artist_s));
            CHECK(text(album, nb, &album_s));
            CHECK(d->lpVtbl->put_Type(d, MediaPlaybackType_Music));
            CHECK(d->lpVtbl->get_MusicProperties(d, &music));
            CHECK(music->lpVtbl->put_Title(music, title_s));
            CHECK(music->lpVtbl->put_Artist(music, artist_s));
            CHECK(music->lpVtbl->QueryInterface(music, &id_IMusicDisplayProperties2, (void **)&extra));
            CHECK(extra->lpVtbl->put_AlbumTitle(extra, album_s));
            if (nu) {
                if (!v->embedded) CHECK(text(art, nu, &art_s));
                CHECK(artwork(d, art_s, art, nu));
            }
        }
        CHECK(d->lpVtbl->Update(d));
    }
    if (v->metadata_changed || old.position != v->position || old.rate != v->rate ||
        old.playback != v->playback || v->playback == 2 || allows(&old, Position) != allows(v, Position))
        CHECK(timeline(e, v));
    if (!old.rate || old.playback != v->playback || old.buffering != v->buffering)
        CHECK(c->lpVtbl->put_PlaybackStatus(c, v->buffering ? MediaPlaybackStatus_Changing : v->playback == 2 ? MediaPlaybackStatus_Playing :
          v->playback == 1 ? MediaPlaybackStatus_Paused : MediaPlaybackStatus_Stopped));
    AcquireSRWLockExclusive(&s->events->lock);
    update(&s->events->queue, v);
    ReleaseSRWLockExclusive(&s->events->lock);
    if (!old.rate) CHECK(c->lpVtbl->put_IsEnabled(c, true));
done:
    DROP(extra);
    DROP(music);
    DROP(d);
    WindowsDeleteString(title_s);
    WindowsDeleteString(artist_s);
    WindowsDeleteString(album_s);
    WindowsDeleteString(art_s);
    return FAILED(hr) ? hr : 0;
}

int bmc_next(uintptr_t h, uint32_t ms, double *value) {
    Session *s = (Session *)h;
    ULONGLONG end = GetTickCount64() + ms;
    Events *q = s->events;
    for (;;) {
        if (GetPropW(s->hwnd, owner) != s) return E_HANDLE;
        AcquireSRWLockExclusive(&q->lock);
        int key = pop(&q->queue, value);
        ReleaseSRWLockExclusive(&q->lock);
        ULONGLONG now = GetTickCount64();
        if (key || now >= end) return key;
        DWORD result = MsgWaitForMultipleObjectsEx(1, &q->ready, (DWORD)min(end - now, INFINITE - 1ULL), QS_ALLINPUT, MWMO_INPUTAVAILABLE);
        if (result == WAIT_FAILED) return E_FAIL;
        if (result == WAIT_TIMEOUT) continue;
        if (result == WAIT_OBJECT_0 + 1) {
            MSG msg;
            if (PeekMessageW(&msg, NULL, 0, 0, PM_REMOVE)) {
                if (msg.message == WM_QUIT) { PostQuitMessage((int)msg.wParam); return E_ABORT; }
                TranslateMessage(&msg);
                DispatchMessageW(&msg);
            }
        }
    }
}
