#pragma once
#include <cstddef>
#include <cstdint>
#include <cstdio>
#include "esp_attr.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"

namespace ota_metrics {
struct Sample {
  uint64_t version;
  uint32_t bytes, total, elapsed, resumes, retries, selected;
  int64_t network, erase, flash, validation, renderer;
};
struct Timer {
  int64_t &sum;
  const int64_t start = esp_timer_get_time();
  explicit Timer(int64_t &target) : sum(target) {}
  ~Timer() { sum += esp_timer_get_time() - start; }
};
struct Record { uint32_t magic; Sample sample; };
extern Record last;
extern portMUX_TYPE mux;
constexpr uint32_t marker = 0x4f544131;
inline void save(const Sample &sample) {
  portENTER_CRITICAL(&mux);
  last.magic = 0;
  last.sample = sample;
  last.magic = marker;
  portEXIT_CRITICAL(&mux);
}
inline int format(char *out, size_t capacity) {
  portENTER_CRITICAL(&mux);
  const Record r = last;
  portEXIT_CRITICAL(&mux);
  const Sample &s = r.sample;
  if (r.magic != marker || !s.total || s.bytes > s.total) return 0;
  return std::snprintf(out, capacity,
      "OTA target=%llu boot_selected=%u bytes=%u/%u total_ms=%u network_ms=%lld erase_ms=%lld "
      "flash_ms=%lld verify_ms=%lld renderer_ms=%lld resumes=%u open_retries=%u network_KiB_s=%llu\n",
      (unsigned long long)s.version, unsigned(s.selected), unsigned(s.bytes), unsigned(s.total), unsigned(s.elapsed),
      (long long)(s.network/1000), (long long)(s.erase/1000), (long long)(s.flash/1000),
      (long long)(s.validation/1000), (long long)(s.renderer/1000), unsigned(s.resumes), unsigned(s.retries),
      s.network > 0 ? 1000000ULL*s.bytes/1024/s.network : 0ULL);
}
}
