#pragma once
#include <cstdint>

namespace holiday_tree {
constexpr bool inSeason(uint32_t localDate) {
  const unsigned md = localDate % 10000;
  return localDate >= 20230101 && ((md >= 1224 && md <= 1231) || (md >= 101 && md <= 108));
}

// The two trunk pixels meet the two-pixel apex at (24,17) and (25,17).
constexpr unsigned width = 10, height = 7;
constexpr char tree[height][width + 1] = {
    "    **    ",
    "    lg    ",
    "   lrgg   ",
    "  lggaed  ",
    "   eblg   ",
    "lgargggbel",
    "    tt    ",
};
struct Rgb { uint8_t r, g, b; };
constexpr Rgb color(char part, unsigned glow) {
  switch (part) {
    case '*': return {255,222,95};
    case 'l': return {45,185,101};
    case 'g': return {18,143,81};
    case 'e': return {12,114,70};
    case 'd': return {10,96,57};
    case 't': return {156,83,28};
    case 'r': return {uint8_t(170 + glow),47,37};
    case 'a': return {uint8_t(170 + glow),uint8_t(116 + glow),49};
    case 'b': return {75,uint8_t(120 + glow),uint8_t(170 + glow)};
    default: return {};
  }
}

// No frame allocation. Only the ornaments breathe, with offset phases.
template<class Wave, class Paint>
void draw(unsigned center, unsigned apex, Wave wave, Paint paint) {
  if (center < width/2 || apex < height) return;
  for (unsigned y=0; y<height; ++y) {
    for (unsigned x=0; x<width; ++x) {
      const char part = tree[y][x];
      if (part == ' ') continue;
      const bool bulb = part == 'r' || part == 'a' || part == 'b';
      const int glow = bulb ? (127 + wave(120, (x*23 + y*13)%120)) / 3 : 0;
      paint(center-width/2+x, apex-height+y, color(part, glow));
    }
  }
}
} // namespace holiday_tree
