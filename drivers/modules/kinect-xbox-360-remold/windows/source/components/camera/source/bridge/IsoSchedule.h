#pragma once

// Drain completions in submission order, even if multiple events are signalled.
// Never let a repeatedly failing low-numbered slot starve the other transfers.
template<unsigned Depth>
struct IsoSchedule {
    static_assert(Depth > 0);
    unsigned head = 0;
    unsigned failures = 0;
    unsigned take() noexcept {
        const unsigned index = head;
        head = (head + 1) % Depth;
        return index;
    }
    void completed() noexcept { failures = 0; }
    // One ring may already contain errors. Allow a second, freshly scheduled
    // ring before reporting a persistent endpoint failure.
    bool retry() noexcept { return ++failures < 2 * Depth; }
};
