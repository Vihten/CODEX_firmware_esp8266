#pragma once

#include <stddef.h>
#include <stdint.h>

// Board Unicode Bitmap 16. Font and UCD notices: ../artwork/unicode_font/NOTICE.txt.
namespace board_unicode_font {
namespace detail {
struct GlyphRange { uint32_t first, last, index; };
struct Range { uint32_t first, last; };

#include "board_unicode_font_data.inc"

template<class T, size_t N>
inline const T* find_range(const T (&ranges)[N], uint32_t scalar) {
    size_t low = 0, high = N;
    while (low < high) {
        const size_t mid = low + (high - low) / 2;
        if (scalar < ranges[mid].first) high = mid;
        else if (scalar > ranges[mid].last) low = mid + 1;
        else return &ranges[mid];
    }
    return nullptr;
}

struct BitReader {
    const uint8_t* data;
    unsigned position = 0;

    unsigned next() {
        const unsigned bit = position++;
        return (data[bit >> 3] >> (7 - (bit & 7))) & 1u;
    }
};

inline constexpr unsigned leaf = 4096;
inline constexpr unsigned root = sizeof(children) / sizeof(children[0]) / 2 - 1;
static_assert(root < leaf && sizeof(values) / sizeof(values[0]) == leaf - 1);
static_assert(sizeof(glyph_ranges) + sizeof(mark_ranges) + sizeof(offsets) +
              sizeof(descriptors) + sizeof(children) + sizeof(values) +
              sizeof(payload) < 2390000, "Reserve at least 10 kB for lookup code and alignment");
} // namespace detail

// True for Unicode 18.0.0 General_Category Mn or Me, including variation selectors.
inline bool nonspacing(uint32_t scalar) {
    return detail::find_range(detail::mark_ranges, scalar) != nullptr;
}

// On success, rows run top to bottom with bit 15 at the left edge.
// On a miss the caller's outputs are preserved.
inline bool lookup(uint32_t scalar, uint16_t (&rows)[16], uint8_t &width) {
    using namespace detail;
    const auto* range = find_range(glyph_ranges, scalar);
    if (!range) return false;

    const uint32_t index = range->index + (scalar - range->first);
    uint32_t offset = offsets[index / 16];
    for (uint32_t i = index & ~15u; i < index; ++i) offset += descriptors[i] & 0x7f;
    const unsigned descriptor = descriptors[index];
    width = descriptor & 0x80 ? 16 : 8;
    const uint8_t* data = payload + offset;

    // Full-sized entries store the original big-endian row bytes directly.
    if ((descriptor & 0x7f) == width * 2u) {
        for (auto &row : rows) {
            row = static_cast<uint16_t>(*data++) << 8;
            if (width == 16) row |= *data++;
        }
    } else {
        BitReader bits{data};
        uint16_t previous = 0;
        for (auto &row : rows) {
            unsigned node = root;
            while (node < leaf) node = children[node * 2 + bits.next()];
            const unsigned symbol = node - leaf;
            uint16_t delta = 0;
            if (symbol == leaf - 1) {
                for (unsigned i = 0; i < 16; ++i) delta = (delta << 1) | bits.next();
            } else {
                delta = values[symbol];
            }
            previous ^= delta;
            row = previous;
        }
    }
    return true;
}
} // namespace board_unicode_font
