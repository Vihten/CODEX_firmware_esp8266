#include "../main/air_alert_visual.hpp"
#include <cassert>

int main() {
  using namespace air_alert;
  for (unsigned level = 1; level <= 2; ++level) {
    unsigned count = 0;
    for (unsigned y = 0; y < 20; ++y) {
      for (unsigned x = 0; x < 50; ++x) {
        const unsigned edge = x < 25 ? x : 49 - x;
        const bool expected = (y == 1 && (level == 1 ? edge >= 1 && edge <= 5 : edge == 3)) ||
                              (y == 2 && edge >= 2 && edge <= 4) ||
                              ((y == 3 || y == 4) && edge == 3);
        const bool marked = silhouettePixel(level, x, y, 50, 20);
        assert(marked == expected);
        count += marked;
      }
    }
    assert(count == (level == 1 ? 20u : 12u));
  }
  assert(!silhouettePixel(1, 50, 1, 50, 20));
  assert(!silhouettePixel(2, 3, 1, 50, 1));
  assert(!isSilhouette(kStaleWarningGlyph) && !isSilhouette(4));
}
