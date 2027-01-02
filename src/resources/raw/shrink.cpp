#include "shrink.h"

#include <algorithm>
#include <atomic>
#include <math.h>
#include <new>
#include <thread>
#include <vector>

namespace {

// What one pixel of the result is made of, along one side.
struct Taps {
    size_t first;             // of the pixels it reads
    std::vector<float> share; // of each of them, 1 together
    size_t near, far;         // those right at it, in `share`, from and up to
};

// Catmull-Rom, as wide as the pixels of the result.
float weight(float x) {
    x = fabsf(x);
    if (x < 1) return (1.5f * x - 2.5f) * x * x + 1;
    if (x < 2) return ((-0.5f * x + 2.5f) * x - 4) * x + 2;
    return 0;
}

std::vector<Taps> along(uint32_t from, uint32_t to) {
    std::vector<Taps> all(to);
    const double step = double(from) / to;
    for (uint32_t i = 0; i < to; i++) {
        const double at = (i + 0.5) * step - 0.5;
        const long low = long(ceil(at - 2 * step)), high = long(floor(at + 2 * step)), last = long(from) - 1;
        Taps &t = all[i];
        t.first = size_t(std::max(0l, low));
        t.share.assign(size_t(std::min(last, high)) - t.first + 1, 0);
        float sum = 0;
        // Beyond the edge is more of the last pixel.
        for (long k = low; k <= high; k++) {
            const float v = weight(float((double(k) - at) / step));
            t.share[size_t(std::min(last, std::max(0l, k))) - t.first] += v;
            sum += v;
        }
        for (float &v : t.share) v /= sum;
        t.near = size_t(std::max(0l, std::min(last, long(ceil(at - step))))) - t.first;
        t.far = size_t(std::max(0l, std::min(last, long(floor(at + step))))) - t.first + 1;
    }
    return all;
}

// The filter goes too far beside hard edges, and in light that shows as black rims around
// highlights. So nothing gets darker or lighter than what is right there. `in(k)` is the
// start of the values of tap `k`.
template <typename In> void mix(const Taps &t, In in, size_t n, float *out, float *low, float *high) {
    std::fill(out, out + n, 0.0f);
    for (size_t k = 0; k < t.share.size(); k++) {
        const auto *p = in(k);
        const float share = t.share[k];
        for (size_t i = 0; i < n; i++) out[i] += share * float(p[i]);
    }
    std::fill(low, low + n, 65535.0f);
    std::fill(high, high + n, 0.0f);
    for (size_t k = t.near; k < t.far; k++) {
        const auto *p = in(k);
        for (size_t i = 0; i < n; i++) {
            low[i] = std::min(low[i], float(p[i]));
            high[i] = std::max(high[i], float(p[i]));
        }
    }
    for (size_t i = 0; i < n; i++) out[i] = std::min(high[i], std::max(low[i], out[i]));
}

} // namespace

std::unique_ptr<uint16_t[]> shrink(const uint16_t *from, size_t stride, uint32_t w, uint32_t h, uint32_t channels, uint32_t to_w, uint32_t to_h) try {
    const size_t n = size_t(to_w) * channels;
    std::unique_ptr<uint16_t[]> out(new (std::nothrow) uint16_t[n * to_h]);
    if (!out) return nullptr;
    const std::vector<Taps> across = along(w, to_w), down = along(h, to_h);
    size_t most = 0;
    for (const Taps &t : down) most = std::max(most, t.share.size());

    static const uint32_t band = 64; // rows of the result at a time
    std::atomic<uint32_t> next{0};
    std::atomic<bool> failed{false};
    const auto work = [&] {
        try {
            // The rows that were made narrower last, each in the place of its number.
            std::vector<float> rows(most * n), line(n), low(n), high(n);
            std::vector<size_t> held(most, SIZE_MAX);
            for (uint32_t y0; !failed && (y0 = next.fetch_add(band)) < to_h;)
                for (uint32_t y = y0; y < std::min(to_h, y0 + band); y++) {
                    const Taps &t = down[y];
                    for (size_t r = t.first; r < t.first + t.share.size(); r++) {
                        if (held[r % most] == r) continue;
                        held[r % most] = r;
                        const uint16_t *row = from + r * stride;
                        float *to = &rows[r % most * n], a[4], b[4];
                        for (uint32_t x = 0; x < to_w; x++)
                            mix(across[x], [&](size_t k) { return row + (across[x].first + k) * channels; }, channels, to + size_t(x) * channels, a, b);
                    }
                    mix(t, [&](size_t k) { return &rows[(t.first + k) % most * n]; }, n, line.data(), low.data(), high.data());
                    uint16_t *to = &out[y * n];
                    for (size_t i = 0; i < n; i++) to[i] = uint16_t(line[i] + 0.5f);
                }
        } catch (...) {
            failed = true;
        }
    };
    std::vector<std::thread> others;
    try {
        for (unsigned i = 1; i < std::thread::hardware_concurrency(); i++) others.emplace_back(work);
    } catch (...) {} // fewer will do
    work();
    for (std::thread &t : others) t.join();
    return failed ? nullptr : std::move(out);
} catch (...) {
    return nullptr;
}
