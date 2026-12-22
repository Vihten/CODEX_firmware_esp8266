#pragma once
#include <algorithm>
#include <cstdint>
#include <cstdio>
#include <cstring>

namespace ota_transfer {
constexpr unsigned maxResumes = 4;
constexpr size_t windowBytes = 128 * 1024;

// Only accept the complete requested suffix. Never append a 200 response,
// a short range or data belonging to a differently sized object.
inline bool suffix(const char *range, uint32_t offset, uint32_t total, int64_t length) {
  if (!offset || offset >= total || !range || (length >= 0 && length != total - offset)) return false;
  char expected[64];
  std::snprintf(expected, sizeof expected, "bytes %u-%u/%u", unsigned(offset), unsigned(total-1), unsigned(total));
  return std::strcmp(range, expected) == 0;
}

// Uncommitted bytes survive reconnects in PSRAM. A failed read is never
// counted, even if a TLS implementation touched part of the destination.
template<class Read, class Resume>
bool fill(uint8_t *data, size_t count, uint32_t offset, unsigned &attempts, Read read, Resume resume) {
  size_t used = 0;
  while (used < count) {
    const size_t wanted = std::min<size_t>(8192, count-used);
    const int got = read(data+used, wanted);
    if (got > 0) {
      if (size_t(got) > wanted) return false;
      used += size_t(got);
      continue;
    }
    if (attempts >= maxResumes || !resume(offset + uint32_t(used), ++attempts)) return false;
  }
  return true;
}
}
