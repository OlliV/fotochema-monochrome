// Makes pictures smaller that are larger than the app can show.
#pragma once
#include <stddef.h>
#include <stdint.h>

#include <memory>

// `from` has `stride` values to a row and `channels` of them to a pixel, as light. The result has
// no gaps. Null if there isn't enough memory.
std::unique_ptr<uint16_t[]> shrink(const uint16_t *from, size_t stride, uint32_t w, uint32_t h, uint32_t channels, uint32_t to_w, uint32_t to_h);
