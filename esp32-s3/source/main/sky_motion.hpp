#pragma once
#include <cstdint>

namespace sky_motion {
// 200 authored frames per revolution. A missed frame cannot skip a whole scene.
inline uint32_t approach(uint32_t phase, uint32_t target, uint32_t ms) {
  const int32_t distance = int32_t((target + 300000 - phase) % 200000) - 100000;
  const int32_t limit = int32_t(ms > 100 ? 100 : ms) * 6;
  const int32_t step = distance < -limit ? -limit : distance > limit ? limit : distance;
  return uint32_t((int32_t(phase) + step + 200000) % 200000);
}
inline unsigned eclipse(unsigned tint) {
  return 4 * tint * (255 - tint) / 255;
}
inline unsigned dawn(unsigned progress) {
  return 4 * progress * (255 - progress) / 255;
}
// Softly compress isolated late frames. Never replay a backlog after a stall.
inline int64_t skipUs(int64_t delta) {
  if (delta <= 45000) return 0;
  return delta > 85000 ? delta - 55000 : (delta - 45000) * 3 / 4;
}
struct Shower {
  uint32_t at = 0;
  bool started = false;
  bool trigger(unsigned users, uint32_t now, unsigned hz) {
    if (users < 3 || (started && now - at < hz * 45)) return false;
    started = true; at = now;
    return true;
  }
  bool active(uint32_t now, unsigned hz) const { return started && now - at < hz * 2; }
};
inline unsigned wakeX(unsigned width, unsigned step) { return width - 1 - step; }
} // namespace sky_motion
