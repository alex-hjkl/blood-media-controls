#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "types.h"
_Static_assert(sizeof(Snapshot) == 72 && offsetof(Snapshot, enabled) == 48, "Snapshot ABI");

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

static inline bool accepts(const Snapshot *s, Key key, double value) {
    if (!allows(s, key)) return false;
    switch (key) {
        case Position: return value >= 0 && value <= 9007199254740991.0 &&
                              (!s->duration || value <= s->duration);
        case Rate: return value >= s->low && value <= s->high;
        default: return true;
    }
}

static inline void update(Inbox *q, const Snapshot *s) {
    bool switched = s->id != q->current.id || s->present != q->current.present;
    if (switched || s->enabled != q->current.enabled || s->duration != q->current.duration ||
        s->low != q->current.low || s->high != q->current.high) {
        unsigned kept = 0;
        for (unsigned i = 0; i < q->count; ++i) {
            Event e = q->events[(q->head + i) % CAPACITY];
            if (!accepts(s, e.key, e.value)) continue;
            if (switched) {
                switch (e.key) {
                    case Position: case Forward: case Backward: case Like: case Dislike: case Bookmark:
                        continue;
                    case Rewind: case FastForward:
                        if (e.value != 0) continue;
                        break;
                    default: break;
                }
            }
            q->events[(q->head + kept++) % CAPACITY] = e;
        }
        q->count = kept;
    }
    q->current = *s;
}
static inline bool push(Inbox *q, Key key, double value) {
    if (q->closed || !accepts(&q->current, key, value)) return false;
    if (q->count == CAPACITY) { q->overflow = true; return false; }
    q->events[(q->head + q->count++) % CAPACITY] = (Event){key, value};
    return true;
}
static inline int pop(Inbox *q, double *value) {
    if (q->overflow) { q->overflow = false; return -1; }
    if (!q->count) return 0;
    Event e = q->events[q->head];
    q->head = (q->head + 1) % CAPACITY;
    --q->count;
    *value = e.value;
    return e.key;
}

uintptr_t bmc_create(uint64_t window);
void bmc_destroy(uintptr_t handle);
int bmc_next(uintptr_t handle, uint32_t ms, double *value);
int bmc_publish(uintptr_t handle, const Snapshot *state,
                const uint8_t *title, size_t nt, const uint8_t *artist, size_t na,
                const uint8_t *album, size_t nb, const uint8_t *art, size_t nu);
