// Cross-component office example: two Windows inboxes and the physical board.
#include "../main/chat_relay.hpp"
#include "../main/board_chat_visual.hpp"
#include <algorithm>
#include <cassert>
#include <array>
#include <cstring>
#include <string>
#include <vector>

namespace {
chat::Relay relay;
uint64_t clockMs = 1000;
int boardReads = 0;
constexpr auto testId = "b3ef7236-c048-4463-bbf2-4b40af509ded";
static_assert(board_chat::kGlyphHeight == 16);

void checkDecoder() {
  const char *p = u8"AéЇ中😀";
  for (uint32_t cp : {0x41u, 0xe9u, 0x407u, 0x4e2du, 0x1f600u})
    assert(board_chat::next(p) == cp);
  assert(*p == '\0');

  for (const char *bytes : {"\x80", "\xc0\xaf", "\xe0\x80\xaf", "\xed\xa0\x80",
                            "\xf0\x80\x80\xaf", "\xf4\x90\x80\x80", "\xff",
                            "\xc2", "\xe2\x82", "\xf0\x9f\x98"}) {
    // Test both a truncated C string and recovery before a valid character.
    for (const std::string suffix : {"", "Z"}) {
      const std::string input = bytes + suffix;
      const char *cursor = input.c_str();
      const char *end = cursor + std::strlen(bytes);
      while (cursor < end) {
        const char *before = cursor;
        const uint32_t replacement = board_chat::next(cursor);
        assert(replacement == 0xfffd);
        assert(cursor > before && cursor <= end);
      }
      if (!suffix.empty()) assert(board_chat::next(cursor) == 'Z');
      assert(*cursor == '\0');
    }
  }
}

// One entry per x coordinate. Separate masks preserve sender/body colour.
using Column = std::array<uint16_t, 2>;
using Frame = std::vector<Column>;

bool capture(board_chat::Scroll &scroll, uint32_t now, Frame &frame) {
  std::fill(frame.begin(), frame.end(), Column{});
  return scroll.draw(now, int(frame.size()), [&](int x, int y, bool heading) {
    assert(x >= 0 && x < int(frame.size()));
    assert(y >= 0 && y < board_chat::kGlyphHeight);
    frame[x][heading] |= uint16_t(1u << y);
  });
}

Frame glyphColumns(uint32_t cp, bool heading) {
  uint16_t rows[16]{};
  uint8_t width = 0;
  assert(board_unicode_font::lookup(cp, rows, width));
  assert(width >= 1 && width <= 16);
  Frame columns(width);
  for (int x = 0; x < width; ++x)
    for (int y = 0; y < 16; ++y)
      if (rows[y] & (0x8000u >> x))
        columns[x][heading] |= uint16_t(1u << y);
  return columns;
}

void checkScroll(int width) {
  relay = {};
  const uint8_t key[32]{1};
  const std::string name = std::string(44, 'a') + u8"Їя";
  const std::string tail = std::string(u8"ЯяЇї@中😀☃\ufe0f😂😉🙂👍✅👋❤\ufe0f🎉\t\ne\u0301\U0010abcd") + "\xff!";
  std::string prefix;
  while (prefix.size() + tail.size() < chat::textLimit)
    prefix.push_back(char('!' + prefix.size() % 94));  // Every printable ASCII glyph.
  const std::string body = prefix + tail;
  assert(relay.enroll(1, name.c_str(), key) == 200);
  assert(relay.send(0, chat::board, chat::board, testId, body.c_str(), clockMs) == 200);

  Frame expected;
  auto append = [&](uint32_t cp, bool heading) {
    const Frame glyph = glyphColumns(cp, heading);
    expected.insert(expected.end(), glyph.begin(), glyph.end());
  };
  for (int i = 0; i < 44; ++i) append('a', true);
  for (char32_t cp : std::u32string(U"Їя: ")) append(cp, true);
  for (char cp : prefix) append(cp, false);
  for (char32_t cp : std::u32string(U"ЯяЇї@中😀☃😂😉🙂👍✅👋❤🎉  ")) append(cp, false);
  Frame accented = glyphColumns('e', false);
  const Frame acute = glyphColumns(0x301, false);
  assert(board_unicode_font::nonspacing(0x301) && acute.size() == accented.size());
  for (size_t x = 0; x < acute.size(); ++x) accented[x][0] |= acute[x][0];
  assert(accented != glyphColumns('e', false));
  expected.insert(expected.end(), accented.begin(), accented.end());

  // Supplementary private-use scalar U+10ABCD reads "10A" above "BCD".
  uint16_t unusedRows[16]{};
  uint8_t unusedWidth = 0;
  assert(!board_unicode_font::lookup(0x10abcd, unusedRows, unusedWidth));
  constexpr char box[16][17] = {
    "################", "#..............#", "#..#..###..#...#", "#.##..#.#.#.#..#",
    "#..#..#.#.###..#", "#..#..#.#.#.#..#", "#.###.###.#.#..#", "#..............#",
    "#..............#", "#.##..###.##...#", "#.#.#.#...#.#..#", "#.##..#...#.#..#",
    "#.#.#.#...#.#..#", "#.##..###.##...#", "#..............#", "################"
  };
  for (int x = 0; x < 16; ++x) {
    Column column{};
    for (int y = 0; y < 16; ++y)
      if (box[y][x] == '#') column[0] |= uint16_t(1u << y);
    expected.push_back(column);
  }
  append(0xfffd, false);
  append('!', false);

  board_chat::Scroll scroll;
  Frame frame(width);
  uint32_t now = UINT32_MAX - 100;
  const int readsBefore = boardReads;
  bool paused = false;
  // Each 75 ms tick advances one pixel, including across uint32_t rollover.
  const int steps = int(expected.size()) + width;
  for (int step = 0; step < steps; ++step, now += 75) {
    const bool active = capture(scroll, now, frame);
    assert(active == (step < steps - 1));
    for (int x = 0; x < width; ++x) {
      const int index = step - (width - 1 - x);
      const Column want = index >= 0 && index < int(expected.size()) ? expected[index] : Column{};
      assert(frame[x] == want);
      if (!paused && want[0]) {
        assert(active);
        Frame resumed(width);
        now += 37;
        assert(capture(scroll, now, resumed) && resumed == frame);
        scroll.pause();
        now += 120000;
        assert(capture(scroll, now, resumed) && resumed == frame);
        now -= 37;  // The loop advances the remaining 38 ms to the next column.
        paused = true;
      }
    }
  }
  assert(paused && !capture(scroll, now, frame));
  assert(boardReads == readsBefore + 1);
}

// Desktop flag marks never scroll as "[a]"; an anonymous message drops the sender name.
Frame scrollAll(const char *name, const char *text) {
  relay = {};
  const uint8_t key[32]{1};
  assert(relay.enroll(1, name, key) == 200);
  assert(relay.send(0, chat::board, chat::board, testId, text, clockMs) == 200);
  board_chat::Scroll scroll;
  Frame frame(1), seen;
  uint32_t now = 1000;
  while (capture(scroll, now, frame)) { seen.push_back(frame[0]); now += 75; }
  return seen;
}

void checkMessageSpeeds() {
  relay = {};
  const uint8_t key[32]{1};
  assert(relay.enroll(1, "PC", key) == 200);
  const char *body = u8"⁣⟦a⟧⁣Hi";
  const unsigned speeds[] = {50, 137, 400, 100};
  for (unsigned speed : speeds) {
    char id[37];
    std::snprintf(id, sizeof(id), "10000000-0000-4000-8000-%012u", speed);
    if (speed == 100) assert(relay.send(0, chat::board, chat::board, id, body, clockMs) == 200);
    else assert(relay.send(0, chat::board, chat::board, id, body, clockMs, speed) == 200);
  }
  Frame expected = glyphColumns('H', false);
  const Frame tail = glyphColumns('i', false);
  expected.insert(expected.end(), tail.begin(), tail.end());
  board_chat::Scroll scroll;
  Frame frame(1);
  uint32_t now = UINT32_MAX - 13;
  for (unsigned speed : speeds) {
    for (unsigned elapsed = 0;; elapsed += 7, now += 7) {
      const unsigned column = elapsed * speed / 7500;
      const bool active = capture(scroll, now, frame);
      if (column >= expected.size()) { assert(!active); break; }
      assert(active && frame[0] == expected[column]);
    }
  }
  assert(!capture(scroll, now, frame));
}

void checkFlags() {
  bool anonymous = true;
  const std::string anon = u8"⁣⟦a⟧⁣", urgent = u8"⁣⟦u⟧⁣";
  assert(std::string(board_chat::stripFlags("Hi", anonymous)) == "Hi" && !anonymous);
  assert(std::string(board_chat::stripFlags((urgent + "Hi").c_str(), anonymous)) == "Hi" && !anonymous);
  assert(std::string(board_chat::stripFlags((anon + urgent + "Hi").c_str(), anonymous)) == "Hi" && anonymous);
  const std::string reaction = u8"⁣⟦r:x⟧⁣Hi";
  assert(std::string(board_chat::stripFlags(reaction.c_str(), anonymous)) == reaction && !anonymous);

  Frame body;
  for (char cp : std::string("Hi")) { const Frame g = glyphColumns(cp, false); body.insert(body.end(), g.begin(), g.end()); }
  // A one-column viewport shows each column of the line exactly once.
  Frame hidden = scrollAll(u8"Олексій", (anon + urgent + "Hi").c_str());
  assert(hidden == body);
  assert(scrollAll(u8"Олексій", (anon + "Hi").c_str()) == body);
  Frame named = scrollAll(u8"Олексій", (urgent + "Hi").c_str());
  assert(named.size() > body.size() &&
         std::any_of(named.begin(), named.end(), [](const Column &c) { return c[1] != 0; }));
  assert(std::equal(body.begin(), body.end(), named.end() - body.size()));
}
}

bool chatBoardTake(ChatBoardMessage &message) {
  auto *entry = relay.first(chat::board, clockMs);
  if (!entry) return false;
  message = entry->message;
  relay.ack(chat::board, message.id);
  ++boardReads;
  return true;
}

int main() {
  checkDecoder();
  const uint8_t key[32]{1};
  assert(relay.enroll(1, u8"Олексій", key) == 200);
  assert(relay.enroll(2, u8"Дімасік", key) == 200);
  assert(relay.enroll(3, u8"Саша", key) == 200);
  constexpr uint16_t desktops = (1u << 1) | (1u << 2);
  constexpr uint16_t selected = desktops | chat::board;
  constexpr auto id = "b3ef7236-c048-4463-bbf2-4b40af509ded";
  constexpr auto body = u8"Зустріч о 14:30.\nПідтвердіть, будь ласка.";
  // An unavailable selection must not create partial inbox deliveries.
  assert(relay.send(0, selected, desktops, id, body, clockMs) == 409);
  assert(!relay.first(desktops, clockMs));
  assert(relay.send(0, selected, selected, id, body, clockMs) == 200);
  for (int index = 1; index <= 2; ++index) {
    auto *entry = relay.first(1u << index, clockMs);
    assert(entry && std::strcmp(entry->message.text, body) == 0);
    assert(std::strcmp(entry->message.name, u8"Олексій") == 0);
    relay.ack(1u << index, id);
  }
  assert(!relay.first(1u, clockMs));
  assert(!relay.first(desktops, clockMs));
  board_chat::Scroll display;
  int lit = 0;
  for (int frame = 0; frame < 900; ++frame) {
    display.draw(uint32_t(clockMs), 50, [&](int x, int y, bool) {
      assert(x >= 0 && x < 50 && y >= 0 && y < board_chat::kGlyphHeight);
      ++lit;
    });
    clockMs += 75;
  }
  assert(lit > 0 && boardReads == 1);
  assert(relay.send(0, selected, selected, id, body, clockMs) == 200);
  assert(!relay.first(selected, clockMs));
  // Uncompressed source glyphs pin the font index, row order and byte order
  // independently of the lookup used to construct expected scrolling frames.
  const uint16_t middle[16] = {
    0x0100,0x0100,0x0100,0x0100,0x3ff8,0x2108,0x2108,0x2108,
    0x2108,0x2108,0x3ff8,0x2108,0x0100,0x0100,0x0100,0x0100
  };
  const uint16_t grin[16] = {
    0x0000,0x03e0,0x0c18,0x1004,0x2002,0x2632,0x4631,0x4001,
    0x4001,0x4ff9,0x2aaa,0x26b2,0x13e4,0x0c18,0x03e0,0x0000
  };
  uint16_t rows[16]{};
  uint8_t width = 0;
  assert(board_unicode_font::lookup(U'中', rows, width) && width == 16);
  assert(std::equal(rows, rows + 16, middle));
  assert(board_unicode_font::lookup(U'😀', rows, width) && width == 16);
  assert(std::equal(rows, rows + 16, grin));
  // Raw picker bitmaps from the vendored Unifont HEX files, in picker order.
  const struct { char32_t cp; uint16_t rows[16]; } picker[] = {
    {U'🙂', {0x0000,0x03e0,0x0c18,0x1004,0x2002,0x2632,0x4631,0x4001,
             0x4001,0x4001,0x2222,0x21c2,0x1004,0x0c18,0x03e0,0x0000}},
    {U'👍', {0x0000,0x0000,0x0000,0x0080,0x0140,0x0140,0x0140,0x0f20,
             0x1118,0x1e80,0x1100,0x1e00,0x1178,0x0f80,0x0000,0x0000}},
    {U'✅', {0x0000,0x0000,0x0000,0x0000,0x0004,0x000a,0x0012,0x0024,
             0x2048,0x5090,0x5120,0x2a40,0x2480,0x1100,0x0e00,0x0000}},
    {U'👋', {0x9012,0x9012,0x4542,0x1aa4,0x2aa0,0x2aa0,0x2aa0,0x2aa6,
             0x2aa9,0x2032,0x2044,0x1008,0x0810,0x07e0,0x0000,0x0000}},
    {U'❤', {0x0000,0x0000,0x3c78,0x7efc,0xfffe,0xfffe,0xfffe,0x7ffc,
             0x7ffc,0x3ff8,0x1ff0,0x0fe0,0x07c0,0x0380,0x0100,0x0000}},
    {U'🎉', {0x0000,0x0000,0x0220,0x0140,0x0008,0x0390,0x064c,0x0a20,
             0x0928,0x10e4,0x1040,0x2180,0x2600,0x3800,0x0000,0x0000}}
  };
  for (const auto &item : picker) {
    assert(board_unicode_font::lookup(item.cp, rows, width) && width == 16);
    assert(std::equal(rows, rows + 16, item.rows));
  }
  assert(glyphColumns('A', false) != glyphColumns('a', false));
  assert(glyphColumns(U'Я', false) != glyphColumns(U'я', false));
  for (char32_t cp : std::u32string(U"@中😀")) {
    const Frame glyph = glyphColumns(cp, false);
    assert(glyph != Frame(glyph.size()));
    assert(glyph != glyphColumns('?', false));
  }
  for (int viewport : {1, 16, 50}) checkScroll(viewport);
  checkFlags();
  checkMessageSpeeds();
}
