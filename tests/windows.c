#include "../native/windows.c"
#include <assert.h>

int main(void) {
    for (int i = 0; i < 3; ++i) {
        uintptr_t h = bmc_create(0);
        assert(h);
        Session *s = (Session *)h;
        assert(!bmc_create((uintptr_t)s->hwnd));
        Snapshot v = {.id = 1, .duration = 30000000, .position = 2000000,
                      .rate = 1, .enabled = 1u << Play, .playback = 2, .present = 1, .metadata_changed = 1};
        const uint8_t title[] = "Signal";
        assert(!bmc_publish(h, &v, title, 6, NULL, 0, NULL, 0, NULL, 0));
        boolean enabled = false;
        assert(SUCCEEDED(s->c->lpVtbl->get_IsPlayEnabled(s->c, &enabled)) && enabled);
        assert(SUCCEEDED(s->c->lpVtbl->get_IsPauseEnabled(s->c, &enabled)) && !enabled);
        MEDIA(MediaPlaybackStatus) status;
        assert(SUCCEEDED(s->c->lpVtbl->get_PlaybackStatus(s->c, &status)));
        assert(status == MediaPlaybackStatus_Playing);
        enqueue(s->events, Play, 0);
        double value;
        assert(bmc_next(h, 50, &value) == Play);
        bmc_destroy(h);
    }
}
