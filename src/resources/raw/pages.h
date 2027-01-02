// Memory for whole pictures, as in src/core/memory.zig: malloc would keep it once it is freed.
#pragma once
#include <stddef.h>
#include <stdlib.h>
#include <sys/mman.h>

#include <memory>

struct Unmap {
    size_t mapped = 0; // bytes, or 0 if it is from malloc
    void operator()(void *p) const {
        if (mapped) munmap(p, mapped);
        else free(p);
    }
};
template <typename T> using Pages = std::unique_ptr<T[], Unmap>;

// Null if there isn't enough memory. What is in it is undefined.
template <typename T> Pages<T> pages(size_t count) {
    const size_t bytes = count * sizeof(T);
    if (bytes < size_t(64) << 20) return Pages<T>(static_cast<T *>(malloc(bytes ? bytes : 1)));
    void *p = mmap(nullptr, bytes, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0);
    return p == MAP_FAILED ? Pages<T>() : Pages<T>(static_cast<T *>(p), Unmap{bytes});
}
