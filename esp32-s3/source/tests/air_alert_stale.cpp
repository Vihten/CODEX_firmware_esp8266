#include "../main/air_alert.hpp"
#include "../main/air_alert_visual.hpp"
#include <cassert>

int main() {
  using namespace air_alert;
  static_assert(!usableTelegramAddress(127, 0));
  static_assert(!usableTelegramAddress(0, 0));
  static_assert(!usableTelegramAddress(169, 254));
  static_assert(!usableTelegramAddress(255, 255));
  static_assert(usableTelegramAddress(149, 154));
  State alert;
  constexpr uint32_t checked = 1000;
  constexpr uint32_t stale = checked + 120000;

  assert(!alert.staleWarning(checked, true, true, true));
  alert.accept(Level::Yellow, true, checked);
  assert(!alert.staleWarning(stale - 1, true, true, true));
  assert(alert.staleWarning(checked, true, false, true));
  assert(alert.staleWarning(checked, true, true, false));
  assert(!alert.staleWarning(stale, false, true, true));
  assert(alert.staleWarning(stale, true, true, true));
  assert(alert.effective(stale, true, true, true) == Level::Yellow);

  Visual visual;
  visual.update(uint8_t(Level::Yellow), checked);
  const auto yellow = visual.update(uint8_t(Level::Yellow), checked + kTransitionMs);
  assert(yellow.amount == 1 && yellow.red > yellow.green && yellow.blue == 0);
  visual.update(kStaleWarningGlyph, stale);
  const auto unavailable = visual.update(kStaleWarningGlyph, stale + kTransitionMs);
  assert(visual.glyphLevel() == kStaleWarningGlyph);
  assert(unavailable.amount == 1 && unavailable.red == unavailable.green && unavailable.green == unavailable.blue);
  assert(iconPixel(kStaleWarningGlyph, 3, 6) && !iconPixel(uint8_t(Level::Yellow), 3, 6));

  alert.startDemo(Level::Red, stale);
  assert(!alert.staleWarning(stale, true, true, false));
  assert(alert.effective(stale, true, true, false) == Level::Red);
  alert.stopDemo();

  alert.accept(Level::Clear, false, stale);
  assert(alert.staleWarning(stale, true, true, false));
  alert.accept(Level::Clear, true, stale);
  assert(!alert.staleWarning(stale, true, true, true));
  assert(alert.effective(stale, true, true, true) == Level::Clear);
  visual.update(uint8_t(Level::Clear), stale + kTransitionMs);
  assert(visual.update(uint8_t(Level::Clear), stale + 2*kTransitionMs).amount == 0);
}
