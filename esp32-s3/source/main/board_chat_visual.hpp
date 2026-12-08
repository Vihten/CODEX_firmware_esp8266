#pragma once

#include "chat_board.hpp"
#include "board_unicode_font.hpp"
#include <cstdint>
#include <cstdio>
#include <cstring>

namespace board_chat {
constexpr int kGlyphHeight = 16;

// Advance only over valid continuation bytes. A bad lead never consumes the
// beginning of the next character or reads beyond the terminating NUL.
inline uint32_t next(const char *&p) {
  const uint8_t lead = uint8_t(*p++);
  if (lead < 128) return lead;
  const unsigned n = lead < 0xc2 || lead > 0xf4 ? 0 :
                     lead < 0xe0 ? 1 : lead < 0xf0 ? 2 : 3;
  if (!n) return 0xfffd;
  uint32_t cp = lead & (0x7f >> (n + 1));
  for (unsigned i = 0; i < n; ++i) {
    const uint8_t b = uint8_t(p[i]);
    if ((b & 0xc0) != 0x80) return 0xfffd;
    cp = (cp << 6) | (b & 63);
  }
  if ((n == 2 && cp < 0x800) || (n == 3 && cp < 0x10000) ||
      (cp >= 0xd800 && cp <= 0xdfff) || cp > 0x10ffff) return 0xfffd;
  p += n;
  return cp;
}

// For characters without a bitmap, show the actual scalar as four or six
// hexadecimal digits inside one cell, two rows of digits for readability.
inline void hexBox(uint32_t cp, uint16_t (&rows)[16]) {
  static constexpr uint16_t digits[] = {
    0x7b6f,0x2c97,0x73e7,0x73cf,0x5bc9,0x79cf,0x79ef,0x7249,
    0x7bef,0x7bcf,0x2bed,0x6bae,0x7927,0x6b6e,0x79e7,0x79e4
  };
  rows[0] = rows[15] = 0xffff;
  for (int y=1; y<15; ++y) rows[y] = 0x8001;
  const int columns = cp > 0xffff ? 3 : 2;
  for (int i=0; i<2*columns; ++i) {
    const unsigned digit = (cp >> (4*(2*columns-1-i))) & 15;
    const int x = (16 - (4*columns-1))/2 + 4*(i%columns);
    const int y = i < columns ? 2 : 9;
    for (int row=0; row<5; ++row)
      rows[y+row] |= ((digits[digit] >> (12-3*row)) & 7u) << (13-x);
  }
}

struct Cell {
  uint16_t rows[kGlyphHeight]{};
  uint8_t width = 0;
  uint16_t end = 0;
};

inline bool invisible(uint32_t cp) {
  return cp == 0xad || cp == 0x061c || (cp >= 0x200b && cp <= 0x200f) ||
         (cp >= 0x202a && cp <= 0x202e) || (cp >= 0x2060 && cp <= 0x206f) ||
         (cp >= 0xfe00 && cp <= 0xfe0f) || cp == 0xfeff ||
         (cp >= 0xe0020 && cp <= 0xe007f) || (cp >= 0xe0100 && cp <= 0xe01ef);
}

// Desktop agents prefix message flags as invisible marks: U+2063 ⟦a⟧ U+2063 for
// anonymous, U+2063 ⟦u⟧ U+2063 for urgent. Skip them so they never scroll as
// "[a]", and report anonymity so the sender name is left off the line.
inline const char *stripFlags(const char *text, bool &anonymous) {
  static constexpr char open[] = "\xE2\x81\xA3\xE2\x9F\xA6", close[] = "\xE2\x9F\xA7\xE2\x81\xA3";
  anonymous = false;
  for (;;) {
    if (std::strncmp(text, open, 6) || (text[6] != 'a' && text[6] != 'u') || std::strncmp(text + 7, close, 6)) return text;
    if (text[6] == 'a') anonymous = true;
    text += 13;
  }
}

// Read one display cell. A cached sliding window keeps font lookups off the
// per-frame path, including when a long message scrolls across a narrow board.
template<unsigned MatrixWidth>
class MatrixScroll {
 public:
  bool awaitingDisplay() const { return active_ && !displayed_; }
  void markDisplayed() {
    if (awaitingDisplay()) {
      chatBoardDisplayed(message_);
      displayed_ = true;
    }
  }
  void pause() { ticking_ = false; }
  template<class Pixel>
  bool draw(uint32_t now, int width, Pixel pixel) {
    if (!active_) {
      if (!chatBoardTake(message_)) return false;
      char id[9];
      std::snprintf(id, sizeof(id), "%08X", unsigned(message_.sender));
      const auto name = message_.name[0] ? message_.name : id;
      bool anonymous;
      const char *text = stripFlags(message_.text, anonymous);
      senderEnd_ = anonymous ? 0 : std::snprintf(line_, sizeof(line_), "%s: ", name);
      std::snprintf(line_ + senderEnd_, sizeof(line_) - senderEnd_, "%s", text);
      active_ = true;
      displayed_ = false;
      ticking_ = false;
      read_ = head_ = count_ = carry_ = 0;
      left_ = width - 1;
    }
    if (ticking_) {
      // At 100%, one column takes 75 ms. Keep fractional columns between frames.
      const uint64_t progress = uint64_t(now - previous_) * message_.scrollPercent + carry_;
      left_ -= int(progress / 7500);
      carry_ = unsigned(progress % 7500);
    }
    previous_ = now;
    ticking_ = true;
    int x = left_;
    for (unsigned i = 0;;) {
      if (i == count_) {
        if (x >= width || count_ == kCells || !line_[read_]) break;
        auto &cell = cells_[(head_ + count_) % kCells];
        readCell(cell);
        if (!cell.width) continue;
        ++count_;
      }
      const auto &cell = cells_[(head_ + i) % kCells];
      if (x + cell.width <= 0) {
        left_ += cell.width;
        x = left_;
        head_ = (head_ + 1) % kCells;
        --count_;
        continue;
      }
      if (x >= width) break;
      for (int dx = x < 0 ? -x : 0; dx < cell.width && x + dx < width; ++dx)
        for (int y=0; y<kGlyphHeight; ++y)
          if (cell.rows[y] & (0x8000u >> dx)) pixel(x+dx, y, cell.end <= senderEnd_);
      x += cell.width;
      ++i;
    }
    if (!count_ && !line_[read_]) active_ = false;
    return active_;
  }
 private:
  void readCell(Cell &cell) {
    cell = Cell{};
    const char *p = line_ + read_;
    uint32_t cp = next(p);
    if (!invisible(cp)) {
      if (cp == '\n' || cp == '\r' || cp == '\t') cp = ' ';
      if (!board_unicode_font::lookup(cp, cell.rows, cell.width)) {
        cell.width = 16;
        hexBox(cp, cell.rows);
      }
      while (*p) {
        const char *after = p;
        const uint32_t mark = next(after);
        if (invisible(mark) || !board_unicode_font::nonspacing(mark)) break;
        uint16_t overlay[kGlyphHeight];
        uint8_t markWidth;
        if (!board_unicode_font::lookup(mark, overlay, markWidth)) break;
        const int shift = (int(cell.width) - int(markWidth)) / 2;
        for (int y = 0; y < kGlyphHeight; ++y)
          cell.rows[y] |= shift >= 0 ? overlay[y] >> shift : uint32_t(overlay[y]) << -shift;
        p = after;
      }
    }
    cell.end = read_ = uint16_t(p - line_);
  }
  // Include both edge cells even when neither is fully visible.
  static constexpr unsigned kCells = (MatrixWidth + 7) / 8 + 1;
  ChatBoardMessage message_{};
  char line_[sizeof(message_.name) + sizeof(message_.text) + 10]{};
  Cell cells_[kCells]{};
  uint16_t senderEnd_ = 0, read_ = 0;
  unsigned head_ = 0, count_ = 0, carry_ = 0;
  int left_ = 0;
  uint32_t previous_ = 0;
  bool ticking_ = false, active_ = false, displayed_ = false;
};
using Scroll = MatrixScroll<50>;
}
