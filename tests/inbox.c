#include "../native/bridge.h"
#include <assert.h>

// Compare the ring to a simple linear FIFO through wrap, overflow and track switches.
static void sequences(void) {
    Inbox q = {0};
    Snapshot s = {.enabled = (1u << Next) | (1u << Position)};
    update(&q, &s);
    Event expected[CAPACITY];
    unsigned count = 0;
    bool overflow = false;
    uint32_t seed = 217;
    for (unsigned i = 0; i < 100000; ++i) {
        seed = 1664525u * seed + 1013904223u;
        unsigned action = seed >> 28;
        if (action < 10) {
            Key key = action < 5 ? Position : Next;
            assert(push(&q, key, i) == (count < CAPACITY));
            if (count < CAPACITY) expected[count++] = (Event){key, i};
            else overflow = true;
        } else if (action == 10) {
            ++s.id;
            update(&q, &s);
            unsigned kept = 0;
            for (unsigned j = 0; j < count; ++j)
                if (expected[j].key == Next) expected[kept++] = expected[j];
            count = kept;
        } else {
            double value;
            int key = pop(&q, &value);
            if (overflow) { assert(key == -1); overflow = false; }
            else if (!count) assert(!key);
            else {
                assert(key == (int)expected[0].key && value == expected[0].value);
                --count;
                for (unsigned j = 0; j < count; ++j) expected[j] = expected[j+1];
            }
        }
        assert(q.count == count);
    }
}

int main(void) {
    sequences();
    Inbox q = {0};
    Snapshot s = {.enabled = 1u << Position};
    update(&q, &s);
    assert(!push(&q, Next, 0));
    for (int i = 0; i < CAPACITY; ++i) assert(push(&q, Position, i));
    assert(!push(&q, Position, 0));
    double value;
    assert(pop(&q, &value) == -1);
    for (int i = 0; i < CAPACITY; ++i) assert(pop(&q, &value) == Position && value == i);
    assert(push(&q, Position, 1));
    ++s.id;
    update(&q, &s);
    assert(!pop(&q, &value));
    assert(push(&q, Position, 2));
    s.enabled = 0;
    update(&q, &s);
    assert(!pop(&q, &value));
    s.enabled = (1u << Next) | (1u << Position) | (1u << Pause);
    update(&q, &s);
    assert(push(&q, Next, 0) && push(&q, Next, 0));
    assert(pop(&q, &value) == Next);
    assert(push(&q, Position, 5) && push(&q, Pause, 0));
    ++s.id;
    update(&q, &s);
    assert(pop(&q, &value) == Next);
    assert(pop(&q, &value) == Pause);
    assert(!pop(&q, &value));
    s.enabled |= (1u << Rate) | (1u << Rewind) | (1u << Like);
    s.low = 1;
    s.high = 2;
    update(&q, &s);
    assert(push(&q, Rate, 2) && push(&q, Position, 90) && push(&q, Next, 0));
    s.high = 1.5;
    s.duration = 80;
    update(&q, &s);
    assert(!push(&q, Rate, 2) && !push(&q, Position, 90));
    s.high = 2;
    s.duration = 100;
    update(&q, &s);
    assert(pop(&q, &value) == Next && !pop(&q, &value));
    assert(push(&q, Rewind, 1) && push(&q, Like, 1) && push(&q, Rewind, 0));
    ++s.id;
    update(&q, &s);
    assert(pop(&q, &value) == Rewind && value == 0 && !pop(&q, &value));
    q.closed = true;
    assert(!push(&q, Next, 0));
}
