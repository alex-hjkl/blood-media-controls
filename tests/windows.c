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
        const uint8_t png[] = { 137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82, 0, 0, 0, 1, 0, 0, 0, 1, 8, 4, 0, 0, 0, 181, 28, 12, 2, 0, 0, 0, 11, 73, 68, 65, 84, 120, 218, 99, 100, 248, 15, 0, 1, 5, 1, 1, 39, 24, 227, 102, 0, 0, 0, 0, 73, 69, 78, 68, 174, 66, 96, 130 };
        v.embedded = 1;
        v.buffering = 1;
        assert(!bmc_publish(h, &v, title, 6, NULL, 0, NULL, 0, png, sizeof png));
        assert(SUCCEEDED(s->c->lpVtbl->get_PlaybackStatus(s->c, &status)));
        assert(status == MediaPlaybackStatus_Changing);
        enqueue(s->events, Play, 0);
        double value;
        assert(bmc_next(h, 50, &value) == Play);
        bmc_destroy(h);
    }
}
