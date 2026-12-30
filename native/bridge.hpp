#pragma once
#include <cstddef>
#include <cstdint>
#include <memory>
#include <mutex>

struct Snapshot {
    uint64_t id;
    int64_t duration, position;
    double rate, low, high;
    uint32_t enabled;
    int32_t playback, repeat, shuffle, present;
    bool allows(unsigned key) const { return (enabled & (1u << key)) != 0; }
};
static_assert(sizeof(Snapshot) == 72 && offsetof(Snapshot, enabled) == 48);

enum Key {
    Play = 1, Pause, Toggle, Stop, Next, Previous, Forward, Backward, Position,
    Rewind, FastForward, Shuffle, Repeat, Rate, Like, Dislike, Bookmark, Record,
    ChannelUp, ChannelDown
};

// Handlers own only the inbox. Closing invalidates even already-dispatched handlers.
class Inbox {
    struct Event { Key key; double value; };
    static constexpr unsigned capacity = 64;
    Event events[capacity]{};
    unsigned head = 0, count = 0;
    bool overflow = false, closed = false;
    Snapshot current{};
    std::mutex lock;
public:
    void update(const Snapshot &s) {
        std::lock_guard guard(lock);
        if (s.id != current.id || s.present != current.present) {
            head = count = 0;
            overflow = false;
        }
        current = s;
    }
    void close() {
        std::lock_guard guard(lock);
        closed = true;
        count = 0;
    }
    bool push(Key key, double value = 0) {
        std::lock_guard guard(lock);
        if (closed || !current.allows(key)) return false;
        if (count == capacity) { overflow = true; return false; }
        events[(head + count++) % capacity] = {key, value};
        return true;
    }
    int pop(double *value) {
        std::lock_guard guard(lock);
        if (overflow) { overflow = false; return -1; }
        while (count) {
            auto event = events[head];
            head = (head + 1) % capacity;
            --count;
            if (!current.allows(event.key)) continue;
            *value = event.value;
            return event.key;
        }
        return 0;
    }
};

extern "C" {
uintptr_t bmc_create(uint64_t window);
void bmc_destroy(uintptr_t handle);
int bmc_next(uintptr_t handle, uint32_t ms, double *value);
int bmc_publish(uintptr_t handle, const Snapshot *state,
                const uint8_t *title, size_t nt, const uint8_t *artist, size_t na,
                const uint8_t *album, size_t nb, const uint8_t *art, size_t nu);
}
