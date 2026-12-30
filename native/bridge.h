#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct {
    uint64_t id;
    int64_t duration, position;
    double rate, low, high;
    uint32_t enabled;
    int32_t playback, repeat, shuffle, present;
} Snapshot;
_Static_assert(sizeof(Snapshot) == 72 && offsetof(Snapshot, enabled) == 48, "Snapshot ABI");

typedef enum {
    Play = 1, Pause, Toggle, Stop, Next, Previous, Forward, Backward, Position,
    Rewind, FastForward, Shuffle, Repeat, Rate, Like, Dislike, Bookmark, Record,
    ChannelUp, ChannelDown
} Key;

static inline bool allows(const Snapshot *s, unsigned key) {
    return (s->enabled & (1u << key)) != 0;
}

// Callers serialize all access. Callbacks retain the inbox independently of the session.
typedef struct { Key key; double value; } Event;
enum { CAPACITY = 64 };
typedef struct {
    Snapshot current;
    Event events[CAPACITY];
    unsigned head, count;
    bool overflow, closed;
} Inbox;

static inline void update(Inbox *q, const Snapshot *s) {
    if (s->id != q->current.id || s->present != q->current.present) {
        q->head = q->count = 0;
        q->overflow = false;
    }
    q->current = *s;
}
static inline bool push(Inbox *q, Key key, double value) {
    if (q->closed || !allows(&q->current, key)) return false;
    if (q->count == CAPACITY) { q->overflow = true; return false; }
    q->events[(q->head + q->count++) % CAPACITY] = (Event){key, value};
    return true;
}
static inline int pop(Inbox *q, double *value) {
    if (q->overflow) { q->overflow = false; return -1; }
    while (q->count) {
        Event e = q->events[q->head];
        q->head = (q->head + 1) % CAPACITY;
        --q->count;
        if (!allows(&q->current, e.key)) continue;
        *value = e.value;
        return e.key;
    }
    return 0;
}

uintptr_t bmc_create(uint64_t window);
void bmc_destroy(uintptr_t handle);
int bmc_next(uintptr_t handle, uint32_t ms, double *value);
int bmc_publish(uintptr_t handle, const Snapshot *state,
                const uint8_t *title, size_t nt, const uint8_t *artist, size_t na,
                const uint8_t *album, size_t nb, const uint8_t *art, size_t nu);
