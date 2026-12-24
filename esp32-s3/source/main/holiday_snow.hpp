#pragma once
#include "subpixel.hpp"

namespace holiday_snow {
constexpr unsigned flakes = 24;

// Interpolate in light output, not PWM input. The LED driver applies gamma 2
// after composition, so the four taps keep the same energy between LED sites.
inline uint8_t blend(unsigned bg, unsigned white, unsigned weight) {
  if (bg >= white || !weight) return uint8_t(bg);
  const unsigned energy = bg*bg*256 + (white*white - bg*bg)*weight;
  return uint8_t(std::sqrt(float(energy) / 256.f) + .5f);
}

// Deterministic lanes, with the same fractional 30 Hz clock as the sky.
// Both wrap endpoints lie outside the display. No particle state or allocation.
template<class Wave, class Paint>
void draw(unsigned width, unsigned height, uint64_t timeQ8, Wave wave, Paint paint) {
  const float breeze = wave(360,0) / 127.f;
  for (unsigned i=0; i<flakes; ++i) {
    const bool near = i%3 == 0;
    const unsigned period = (near ? 216 : 324) + (i*47)%91;
    const unsigned cycle = period*256;
    const unsigned phase = (unsigned(timeQ8 % cycle) + cycle*((i*13)%flakes)/flakes) % cycle;
    const float y = float(phase)*(height+1)/cycle - 1.f;
    const float x = (i+.5f)*width/flakes - .5f + breeze +
        wave(150+(i*31)%120, i*43) * (near ? .012f : .007f);
    const auto taps = subpixel::footprint(x,y);
    const unsigned white = (near ? 165 : 100) + (i*17)%26;
    for (unsigned j=0; j<4; ++j) {
      const int px = taps.x + int(j&1), py = taps.y + int(j>>1);
      if (unsigned(px) >= width || unsigned(py) >= height || !taps.weight[j]) continue;
      paint(unsigned(px),unsigned(py),white,taps.weight[j]);
    }
  }
}
} // namespace holiday_snow
