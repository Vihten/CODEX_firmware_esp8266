#pragma once

#include <cstddef>
#include <cstdint>
#include <initializer_list>

namespace air_alert {

enum class Level : uint8_t { Clear = 0, Yellow = 1, Red = 2, Unknown = 3, Unspecified = 4 };

// An edit can change the active level but never start or end an alert.
constexpr bool sameEventLevel(Level previous, Level next) {
  return previous == next || ((previous == Level::Unspecified || previous == Level::Red || previous == Level::Yellow) &&
      (next == Level::Yellow || next == Level::Red));
}
enum class Failure : uint8_t { None, Memory, Dns, Tls, Write, Read, Http, Payload, Timeout };

constexpr uint32_t kPollBudgetMs = 8000;
namespace detail {
// Secondary admission still uses its 8 s bound. Municipal pages share one
// deadline, with extra download time available only on body progress.
constexpr uint32_t kMunicipalPollBudgetMs = 10000;
constexpr int64_t kMunicipalConnectUs = 4500000;
constexpr int64_t kParseBudgetUs = 1000000;

// Only fresh body progress can borrow time from the poll. Never revive an
// expired read or shorten a later page's already tight deadline.
constexpr int64_t municipalReadDeadline(int64_t deadline, int64_t pageDeadline,
                                        int64_t pollDeadline, int64_t now) {
  if (now >= deadline) return deadline;
  // Keep the original 100 ms margin when pagination has less time left.
  const int64_t pageLimit = pageDeadline - 100000;
  const int64_t pollLimit = pollDeadline - kParseBudgetUs;
  const int64_t limit = pageLimit > pollLimit ? pageLimit : pollLimit;
  const int64_t next = now + 750000 < limit ? now + 750000 : limit;
  return next > deadline ? next : deadline;
}
}  // namespace detail

constexpr bool usableTelegramAddress(uint8_t first, uint8_t second) {
  return first != 0 && first != 127 && first < 224 && (first != 169 || second != 254);
}

enum class FetchPhase : uint8_t { None, Dns, Connect, Write, Read, Parse };
constexpr const char *fetchPhaseName(FetchPhase phase) {
  switch (phase) {
    case FetchPhase::None: return "none";
    case FetchPhase::Dns: return "dns";
    case FetchPhase::Connect: return "connect";
    case FetchPhase::Write: return "write";
    case FetchPhase::Read: return "read";
    case FetchPhase::Parse: return "parse";
  }
  return "unknown";
}

constexpr const char *failureName(Failure failure) {
  switch (failure) {
    case Failure::None: return "none";
    case Failure::Memory: return "memory";
    case Failure::Dns: return "dns";
    case Failure::Tls: return "tls";
    case Failure::Write: return "write";
    case Failure::Read: return "read";
    case Failure::Http: return "http";
    case Failure::Payload: return "payload";
    case Failure::Timeout: return "timeout";
  }
  return "unknown";
}

struct PollJob {
  bool cityThreat = false;
  uint32_t generation = 0;
  uint32_t knownHeadId = 0, knownEventId = 0;
  Level knownLevel = Level::Unknown;
  int64_t knownEventTime = 0;
};

struct PollResult {
  bool cityThreat = false;
  uint32_t generation = 0;
  uint32_t headId = 0, messageId = 0;
  int64_t messageTime = 0;
  Level level = Level::Unknown;
  int httpStatus = 0;
  bool valid = false;
  Failure failure = Failure::None;
  uint32_t elapsedMs = 0;
  // Last attempted page only; elapsedMs covers the entire bounded poll.
  // Phase is the last phase entered, retained on success or failure.
  FetchPhase fetchPhase = FetchPhase::None;
  uint8_t pageAttempt = 0;  // One-based, at most three.
  uint32_t bodyBytes = 0, wireBytes = 0, readCalls = 0, readWaits = 0;
  uint32_t dnsMs = 0, connectMs = 0, writeMs = 0, readMs = 0, parseMs = 0;
  int tlsError = 0, tlsCode = 0, tlsFlags = 0;
  uint32_t heapBeforeTls = 0, largestBeforeTls = 0;
  int64_t clockBeforeTls = 0;
  uint32_t retryAfterMs = 30000;
};

constexpr bool active(Level level) {
  return level == Level::Yellow || level == Level::Red || level == Level::Unspecified;
}

constexpr unsigned priority(Level level) {
  return level == Level::Red ? 3 : level == Level::Unspecified ? 2 : level == Level::Yellow ? 1 : 0;
}

struct State {
  uint32_t telegramHeadId = 0, telegramMessageId = 0;
  int64_t telegramMessageTime = 0;
  Level last = Level::Unknown;
  bool seen = false;
  bool freshnessExpired = true;
  uint32_t checkedAt = 0;
  bool confirmingDowngrade = false;
  uint8_t demoLevel = 0;
  uint32_t demoAt = 0;

  void accept(Level level, bool valid, uint32_t now) {
    // Only verified explicit states may replace a warning or refresh its age.
    if (!valid || (level != Level::Clear && !active(level))) return;
    last = level;
    seen = true;
    freshnessExpired = false;
    checkedAt = now;
  }

  bool accept(const PollResult &result, uint32_t generation, uint32_t now) {
    if (result.generation != generation) return false;
    const bool pending = confirmingDowngrade;
    confirmingDowngrade = false;
    if (!result.valid || !result.messageId || (result.level != Level::Clear && !active(result.level))) return false;
    if (result.valid && result.messageId &&
        (result.headId < result.messageId || result.messageTime < 1577836800 ||
         result.headId < telegramHeadId || result.messageId < telegramMessageId ||
         (result.messageId == telegramMessageId &&
          (!sameEventLevel(last, result.level) || result.messageTime != telegramMessageTime)))) return false;
    // Telegram does not provide an edit revision. Require a second matching
    // poll before a same-ID downgrade; a single stale copy cannot undo red.
    if (!pending && result.messageId == telegramMessageId &&
        last == Level::Red && result.level == Level::Yellow) {
      confirmingDowngrade = true;
      return false;
    }
    accept(result.level, result.valid, now);
    if (result.valid && result.messageId) {
      telegramHeadId = result.headId;
      telegramMessageId = result.messageId;
      telegramMessageTime = result.messageTime;
    }
    return result.valid && (result.level == Level::Clear || active(result.level));
  }

  bool fresh(uint32_t now, bool connected, bool configured) const {
    return seen && !freshnessExpired && connected && configured &&
        uint32_t(now - checkedAt) < 120000;
  }

  // Service every iteration so expired timestamps cannot revive after a full millis cycle.
  void expire(uint32_t now) {
    if (seen && uint32_t(now - checkedAt) >= 120000) freshnessExpired = true;
    if (active(static_cast<Level>(demoLevel)) && uint32_t(now - demoAt) >= 60000)
      stopDemo();
  }

  bool manual(uint32_t now) const {
    return (demoLevel == 1 || demoLevel == 2) && uint32_t(now - demoAt) < 60000;
  }

  uint32_t remainingSeconds(uint32_t now) const {
    return manual(now) ? (60000 - uint32_t(now - demoAt) + 999) / 1000 : 0;
  }

  Level effective(uint32_t now, bool enabled, bool connected, bool configured) const {
    // Losing freshness never turns an active warning into an all-clear.
    const Level real = !enabled ? Level::Clear :
        (fresh(now, connected, configured) || active(last) ? last : Level::Unknown);
    if (!manual(now)) return real;
    const Level demo = static_cast<Level>(demoLevel);
    return priority(real) > priority(demo) ? real : demo;
  }

  bool staleWarning(uint32_t now, bool enabled, bool connected, bool configured) const {
    return enabled && active(last) && !fresh(now, connected, configured) &&
        (!manual(now) || priority(last) > priority(static_cast<Level>(demoLevel)));
  }

  void startDemo(Level level, uint32_t now) {
    if (level != Level::Yellow && level != Level::Red) return;
    demoLevel = uint8_t(level);
    demoAt = now;
  }
  void stopDemo() { demoLevel = 0; demoAt = 0; }
  void clearDemo() { stopDemo(); }
  void reset() { *this = State{}; }
};

// Separate from the settings schema and former providers' runtime state.
struct TelegramRecord {
  uint32_t magic = 0x54470100, headId = 0, messageId = 0, messageTime = 0;
  uint32_t level = 3, crc = 0;
};
inline uint32_t checksum(const TelegramRecord &record) {
  uint32_t hash = 2166136261u;
  for (uint32_t word : {record.magic, record.headId, record.messageId, record.messageTime, record.level})
    for (unsigned shift = 0; shift < 32; shift += 8) { hash ^= (word >> shift) & 255; hash *= 16777619u; }
  return hash;
}
inline bool valid(const TelegramRecord &record) {
  return record.magic == 0x54470100 && record.messageId && record.headId >= record.messageId &&
      record.messageTime >= 1577836800 && (record.level <= 2 || record.level == 4) && record.crc == checksum(record);
}

// Pure bounded helpers, also exercised by the native contract tests.
bool parseBody(const char *body, size_t length, Level &level);
uint32_t retryAfterMs(const char *value);

bool startPolling();
bool submit(const PollJob &job);
bool receive(PollResult &result);
// Numeric observations across a complete poll, after all response/TLS RAII cleanup.
// Other network tasks run concurrently, so a delta alone does not prove a leak.
struct MemoryStats {
  PollResult result{};
  uint32_t polls = 0, sampledAt = 0, heapBefore = 0, heapAfter = 0, largestAfter = 0;
  uint32_t psramBefore = 0, psramAfter = 0;
  bool cityThreat = false;
};
MemoryStats memoryStats();

bool busy();
// Last worker stack high-water sample in bytes; initially zero.
uint32_t workerStackFree();

}  // namespace air_alert
