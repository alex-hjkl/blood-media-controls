#include "../native/bridge.h"
#include <assert.h>

int main(void) {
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
    q.closed = true;
    assert(!push(&q, Next, 0));
}
