#include "../main/weekly.hpp"
#include <cassert>

int main() {
  weekly::Store week, lifetime;
  constexpr uint32_t monday = 20261109;
  weekly::Entry wire;
  wire.clientId = 0x87654321;
  wire.tokens = 120;
  wire.rgb = 0x123456;
  std::strcpy(wire.name, "Work");
  weekly::setRevision(wire, 1794240000000ULL);

  // Older firmware applied the display override before persisting both rows.
  auto legacy = wire;
  legacy.rgb = 0xff4545;
  bool changed = false, allChanged = false;
  assert(weekly::mergeV2(week, lifetime, monday, legacy, 900, changed, allChanged));
  assert(changed && allChanged);
  const auto beforeWeek = weekly::checksum(week);
  const auto beforeLifetime = weekly::checksum(lifetime);
  auto replay = [&](const weekly::Entry &entry, uint64_t total, bool accepted) {
    changed = allChanged = true;
    assert(weekly::mergeV2(week, lifetime, monday, entry, total, changed, allChanged) == accepted);
    assert(!changed && !allChanged);
    assert(weekly::checksum(week) == beforeWeek);
    assert(weekly::checksum(lifetime) == beforeLifetime);
  };
  replay(wire, 900, true);
  replay(wire, 900, true);
  replay(wire, 901, false);
  auto conflict = wire;
  conflict.tokens--;
  replay(conflict, 900, false);
  conflict = wire;
  conflict.name[0] = 'D';
  replay(conflict, 900, false);

  weekly::setRevision(wire, weekly::revision(wire) + 1);
  wire.tokens = 100;
  assert(weekly::mergeV2(week, lifetime, monday, wire, 800, changed, allChanged));
  assert(changed && allChanged);
  assert(week.entries[0].tokens == 100 && lifetime.entries[0].tokens == 800);
  assert(week.entries[0].rgb == wire.rgb && lifetime.entries[0].rgb == wire.rgb);
}
