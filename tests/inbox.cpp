#include "../native/bridge.hpp"
#include <cassert>
#include <thread>

int main() {
    Inbox q;
    Snapshot s{};
    s.enabled = 1u << Position;
    q.update(s);
    assert(!q.push(Next));
    for (int i = 0; i < 64; ++i) assert(q.push(Position, i));
    assert(!q.push(Position));
    double value;
    assert(q.pop(&value) == -1);
    for (int i = 0; i < 64; ++i) assert(q.pop(&value) == Position && value == i);
    assert(q.push(Position));
    ++s.id;
    q.update(s);
    assert(!q.pop(&value));
    std::thread producer([&] { for (int i = 0; i < 10000; ++i) q.push(Position, i); });
    for (int i = 0; i < 10000; ++i) q.pop(&value);
    q.close();
    producer.join();
    assert(!q.push(Position));
}
