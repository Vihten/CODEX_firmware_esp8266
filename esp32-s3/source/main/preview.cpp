#include "preview.hpp"

#include <atomic>
#include <cstring>
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/semphr.h"

static_assert(PROJECT_WIDTH > 0 && PROJECT_WIDTH <= 128 && PROJECT_HEIGHT > 0 && PROJECT_HEIGHT <= 128,
              "Preview dimensions must fit the matrix protocol");
static_assert(PROJECT_PIXELS == PROJECT_WIDTH * PROJECT_HEIGHT, "Preview size mismatch");

namespace {
StaticSemaphore_t mutexStorage;
SemaphoreHandle_t mutex = nullptr;
std::atomic<uint32_t> requestedAt{0};
std::atomic<bool> requested{false};
uint8_t packet[kPreviewFrameBytes] = {};
uint32_t capturedAt = 0;
bool valid = false;
std::atomic<uint32_t> periodMs{kPreviewPeriodMs};

// One renderer writer. Only diagnostic readers scan the buckets.
struct FrameBucket {
  std::atomic<uint32_t> second{0};
  std::atomic<uint32_t> worstUs{0};
};
constexpr unsigned kWindowSeconds = 10;
FrameBucket intervals[kWindowSeconds];

void observeFrame(uint32_t sequence) {
  static uint32_t previousSequence = 0;
  static int64_t previousUs = 0;
  // Retained black repeats the sequence. Rebase on wake and after skipped
  // sequences (maintenance can transmit without calling capturePreview).
  if (sequence == previousSequence) {
    previousUs = 0;
    return;
  }
  const int64_t currentUs = esp_timer_get_time();
  if (previousUs && sequence - previousSequence == 1) {
    const int64_t elapsed = currentUs - previousUs;
    const uint32_t interval = elapsed > UINT32_MAX ? UINT32_MAX : uint32_t(elapsed);
    const uint32_t second = uint32_t(currentUs / 1000000);
    auto &bucket = intervals[second % kWindowSeconds];
    if (bucket.second.load(std::memory_order_relaxed) != second) {
      bucket.worstUs.store(interval, std::memory_order_relaxed);
      bucket.second.store(second, std::memory_order_release);
    } else if (interval > bucket.worstUs.load(std::memory_order_relaxed)) {
      bucket.worstUs.store(interval, std::memory_order_relaxed);
    }
  }
  previousSequence = sequence;
  previousUs = currentUs;
}

void little16(uint8_t *target, uint16_t value) {
  target[0] = uint8_t(value); target[1] = uint8_t(value >> 8);
}
void little32(uint8_t *target, uint32_t value) {
  for (unsigned byte = 0; byte < 4; ++byte) target[byte] = uint8_t(value >> (byte * 8));
}
}

uint32_t previewPeriodMs() { return periodMs.load(std::memory_order_relaxed); }
void setPreviewPeriodMs(uint32_t period) { periodMs.store(period, std::memory_order_relaxed); }

uint32_t worstFrameIntervalUs() {
  const uint32_t second = uint32_t(esp_timer_get_time() / 1000000);
  uint32_t worst = 0;
  for (const auto &bucket : intervals) {
    if (second - bucket.second.load(std::memory_order_acquire) >= kWindowSeconds) continue;
    const uint32_t sample = bucket.worstUs.load(std::memory_order_relaxed);
    if (sample > worst) worst = sample;
  }
  return worst;
}

bool initializePreview() {
  if (!mutex) mutex = xSemaphoreCreateMutexStatic(&mutexStorage);
  return mutex != nullptr;
}

void capturePreview(const uint8_t *grb, uint8_t brightness, uint32_t sequence,
                    uint32_t now, PreviewMapping mapping, PreviewChannel channel) {
  observeFrame(sequence);
  if (!mutex || !grb || !mapping || !requested.load(std::memory_order_acquire) ||
      uint32_t(now - requestedAt.load(std::memory_order_relaxed)) > 1500) return;
  if (xSemaphoreTake(mutex, 0) != pdTRUE) return;
  if (valid && uint32_t(now - capturedAt) < previewPeriodMs() - 6U) { xSemaphoreGive(mutex); return; }
  std::memcpy(packet, "LFP1", 4);
  little16(packet + 4, PROJECT_WIDTH); little16(packet + 6, PROJECT_HEIGHT);
  little32(packet + 8, sequence); little32(packet + 12, now);
  packet[16] = brightness; packet[17] = 1;
  for (unsigned y = 0; y < PROJECT_HEIGHT; ++y) {
    for (unsigned x = 0; x < PROJECT_WIDTH; ++x) {
      const size_t source = size_t(mapping(uint8_t(x), uint8_t(y))) * 3;
      const size_t destination = kPreviewHeaderBytes + (y * PROJECT_WIDTH + x) * 3;
      packet[destination] = channel ? channel(grb[source + 1]) : grb[source + 1];
      packet[destination + 1] = channel ? channel(grb[source]) : grb[source];
      packet[destination + 2] = channel ? channel(grb[source + 2]) : grb[source + 2];
    }
  }
  capturedAt = now; valid = true;
  xSemaphoreGive(mutex);
}

bool copyPreview(uint8_t *output, size_t capacity, uint32_t now) {
  if (!mutex || !output || capacity < kPreviewFrameBytes) return false;
  requestedAt.store(now, std::memory_order_relaxed);
  requested.store(true, std::memory_order_release);
  if (xSemaphoreTake(mutex, pdMS_TO_TICKS(2)) != pdTRUE) return false;
  const bool fresh = valid && uint32_t(now - capturedAt) <= 500;
  if (fresh) std::memcpy(output, packet, sizeof(packet));
  xSemaphoreGive(mutex);
  return fresh;
}
