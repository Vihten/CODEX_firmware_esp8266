#pragma once

#include <cstdint>

namespace air_alert {
constexpr uint32_t kTransitionMs = 600;
constexpr unsigned kIconWidth = 13, kIconHeight = 8;
constexpr uint8_t kStaleWarningGlyph = 5;  // Presentation only, never an official level.

struct Overlay {
  float red = 0, green = 0, blue = 0, amount = 0;
};

class Visual {
 public:
  Overlay update(uint8_t level, uint32_t now) {
    const uint32_t elapsed = now - startedAt_;
    if (elapsed >= kTransitionMs) current_ = from_ = to_;
    else {
      const float t = float(elapsed) / kTransitionMs;
      current_ = {from_.red + (to_.red - from_.red) * t,
                  from_.green + (to_.green - from_.green) * t,
                  from_.blue + (to_.blue - from_.blue) * t,
                  from_.amount + (to_.amount - from_.amount) * t};
    }
    // Verified active with unspecified cause is distinct from unavailable data.
    level = level == 1 || level == 2 || level == 4 || level == kStaleWarningGlyph ? level : 0;
    if (level != level_) {
      level_ = level;
      if (level) glyphLevel_ = level;
      from_ = to_ = current_;
      to_.amount = level ? 1.0f : 0.0f;
      if (level == 1) { to_.red = 96; to_.green = 67; to_.blue = 0; }
      if (level == 2) { to_.red = 96; to_.green = 6; to_.blue = 0; }
      if (level == 4) { to_.red = 80; to_.green = 44; to_.blue = 0; }
      if (level == kStaleWarningGlyph) { to_.red = to_.green = to_.blue = 76; }
      startedAt_ = now;
    }
    return current_;
  }
  Overlay overlay() const { return current_; }
  uint8_t glyphLevel() const { return glyphLevel_; }

 private:
  Overlay from_, to_, current_;
  uint32_t startedAt_ = 0;
  uint8_t level_ = 0;
  uint8_t glyphLevel_ = 0;
};

// One pulse per second with short softened edges, driven by the renderer clock.
inline float cityBlinkGain(bool enabled, uint32_t now) {
  if (!enabled) return 1.0f;
  const uint32_t phase = now % 1000;
  if (phase < 100) return float(phase) / 100;
  if (phase < 450) return 1.0f;
  if (phase < 550) return float(550 - phase) / 100;
  return 0.0f;
}

inline bool cornerPixel(unsigned x, unsigned y, unsigned width, unsigned height) {
  if (x >= width || y >= height || y >= kIconHeight) return false;
  const unsigned extent = kIconWidth < width / 2 ? kIconWidth : width / 2;
  return x < extent || x >= width - extent;
}

inline bool indicatorVisible(float amount, bool on, bool maintenance, uint8_t brightness) {
  return amount > 0 && on && !maintenance && brightness;
}

inline bool iconPixel(uint8_t level, unsigned x, unsigned y) {
  if (x >= kIconWidth || y >= kIconHeight) return false;
  // Exact compact reference silhouettes: drone rows 5/3/1/1, rocket 1/3/1/1.
  // Shift the silhouettes into the dark outer corners; noses end at (3,4).
  static constexpr char drone[kIconHeight][kIconWidth + 1] = {
      ".............", ".#####.......", "..###........", "...#.........",
      "...#.........", ".............", ".............", "............."};
  static constexpr char rocket[kIconHeight][kIconWidth + 1] = {
      ".............", "...#.........", "..###........", "...#.........",
      "...#.........", ".............", ".............", "............."};
  static constexpr char unspecified[kIconHeight][kIconWidth + 1] = {
      ".............", "......##.....", "......##.....", "......##.....",
      "......##.....", ".............", "......##.....", "............."};
  static constexpr char stale[kIconHeight][kIconWidth + 1] = {
      ".............", "..###........", ".#...#.......", "....#........",
      "...#.........", ".............", "...#.........", "............."};
  const auto *glyph = level == 1 ? drone : level == 2 ? rocket :
      level == 4 ? unspecified : level == kStaleWarningGlyph ? stale : nullptr;
  return glyph && glyph[y][x] == '#';
}

inline bool isSilhouette(uint8_t level) { return level == 1 || level == 2; }

// Use the exact same mirrored mask on the scene, chat and service screens.
inline bool silhouettePixel(uint8_t level, unsigned x, unsigned y, unsigned width, unsigned height) {
  if (!isSilhouette(level) || !cornerPixel(x, y, width, height)) return false;
  return iconPixel(level, x < width / 2 ? x : width - 1 - x, y);
}

inline bool iconBackdrop(uint8_t level, unsigned x, unsigned y) {
  if (x >= kIconWidth || y >= kIconHeight) return false;
  for (int dy = -1; dy <= 1; ++dy) for (int dx = -1; dx <= 1; ++dx)
    if (iconPixel(level, unsigned(int(x) + dx), unsigned(int(y) + dy))) return true;
  return false;
}

// The background is already brightness-scaled GRB. Never rescale the scene.
inline uint8_t composite(uint8_t background, float channel, float amount, uint8_t brightness) {
  const unsigned raw = unsigned(channel + .5f);
  const unsigned target = brightness == 255 ? raw : (raw * (brightness + 1)) >> 8;
  return uint8_t(background * (1 - amount) + target * amount + .5f);
}
}  // namespace air_alert
