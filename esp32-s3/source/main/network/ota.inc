// Private implementation unit; included only by network.cpp.
enum class OtaPhase : uint8_t {
  Manifest = 1, Image, Renderer, Recovery, BootConfirmation, Deadline, Transfer, Validation, BootSelection
};
void reportOtaFailure(OtaPhase phase, int32_t reason, uint32_t elapsed, unsigned retries = 0) {
  diagnostic_log::Snapshot failure;
  failure.reason = reason;
  failure.detail = static_cast<int32_t>(phase);
  failure.elapsed_ms = elapsed;
  failure.attempts = retries;
  diagnostics::event(diagnostics::Level::Warning, diagnostics::Module::Ota,
                     diagnostics::Code::UpdateFailed, failure);
}
uint32_t otaElapsed() { return uptimeMs() - (model.otaDeadline - kOtaCycleMs); }
bool otaExpired() { return due(uptimeMs(), model.otaDeadline); }

struct HttpHeaders { char location[1024] = {}; char range[64] = {}; bool encoded = false, invalidRange = false; };
esp_err_t httpEvent(esp_http_client_event_t *event) {
  if (event->event_id != HTTP_EVENT_ON_HEADER || !event->user_data) return ESP_OK;
  auto &headers = *static_cast<HttpHeaders *>(event->user_data);
  if (!strcasecmp(event->header_key, "Content-Range")) {
    if (*headers.range || !event->header_value || !*event->header_value ||
        std::strlen(event->header_value) >= sizeof headers.range) headers.invalidRange = true;
    else copy(headers.range, event->header_value);
  }
  if (!strcasecmp(event->header_key, "Location")) copy(headers.location, event->header_value);
  if (!strcasecmp(event->header_key, "Content-Encoding") && strcasecmp(event->header_value, "identity")) headers.encoded = true;
  return ESP_OK;
}
bool githubRequestUrl(const char *source, uint64_t cacheKey, char (&url)[1024]) {
  // Keep the published API URLs compatible with older installed firmware.
  constexpr char raw[] = "https://raw.githubusercontent.com/Vihten/CODEX_firmware_esp8266/refs/heads/main/esp32-s3";
  int length;
  if (!std::strcmp(source, kFirmwareUrl))
    length = std::snprintf(url, sizeof(url), "%s/firmware.bin?version=%llu", raw, (unsigned long long)cacheKey);
  else if (!std::strcmp(source, "https://api.github.com/repos/Vihten/CODEX_firmware_esp8266/contents/esp32-s3/manifest.json?ref=main"))
    length = std::snprintf(url, sizeof(url), "%s/manifest.json?check=%016llx", raw, (unsigned long long)cacheKey);
  else length = std::snprintf(url, sizeof(url), "%s", source);
  return length >= 0 && size_t(length) < sizeof(url);
}
bool githubHttps(const char *url) {
  if (std::strncmp(url, "https://", 8)) return false;
  const char *end = std::strchr(url + 8, '/'); if (!end) return false;
  const size_t length = end - (url + 8);
  for (const char *host : {"api.github.com", "raw.githubusercontent.com", "objects.githubusercontent.com", "github.com"})
    if (std::strlen(host) == length && !std::strncmp(url + 8, host, length)) return true;
  return false;
}
class Download {
  esp_http_client_handle_t client_ = nullptr;
  HttpHeaders headers_;
  const uint32_t deadline_;
  int32_t reason_ = ESP_FAIL;
  unsigned retries_ = 0;
  bool retryable_ = false;

  int timeoutMs() const {
    const uint32_t now = uptimeMs();
    return due(now, deadline_) ? 0 : int(std::min(uint32_t(8000), deadline_ - now));
  }
  bool openOnce(const char *source, uint64_t cacheKey, uint32_t offset, uint32_t total) {
    retryable_ = false;
    char url[1024];
    if (!githubRequestUrl(source, cacheKey, url)) { reason_ = ESP_ERR_INVALID_ARG; return false; }
    for (unsigned redirects = 0; redirects <= 4; ++redirects) {
      const int timeout = timeoutMs();
      if (!timeout) { reason_ = ESP_ERR_TIMEOUT; return false; }
      if (!githubHttps(url)) { reason_ = ESP_ERR_INVALID_ARG; return false; }
      headers_ = {};
      esp_http_client_config_t config{}; config.url = url; config.crt_bundle_attach = esp_crt_bundle_attach;
      config.timeout_ms = timeout; config.buffer_size = 4096; config.buffer_size_tx = 1024;
      config.disable_auto_redirect = true; config.event_handler = httpEvent; config.user_data = &headers_;
      client_ = esp_http_client_init(&config);
      if (!client_) { reason_ = ESP_ERR_NO_MEM; return false; }
      esp_http_client_set_header(client_, "Accept", "application/vnd.github.raw+json");
      esp_http_client_set_header(client_, "Accept-Encoding", "identity");
      esp_http_client_set_header(client_, "Cache-Control", "no-cache");
      esp_http_client_set_header(client_, "User-Agent", "LED-Forge-ESP32-S3");
      if (offset) {
        char range[32];
        std::snprintf(range, sizeof range, "bytes=%u-", unsigned(offset));
        if (esp_http_client_set_header(client_, "Range", range) != ESP_OK) {
          reason_ = ESP_ERR_NO_MEM; return false;
        }
      }
      reason_ = esp_http_client_open(client_, 0);
      if (reason_ != ESP_OK) { retryable_ = true; return false; }
      const int headerTimeout = timeoutMs();
      if (!headerTimeout) { reason_ = ESP_ERR_TIMEOUT; return false; }
      esp_http_client_set_timeout_ms(client_, headerTimeout);
      const int64_t length = esp_http_client_fetch_headers(client_);
      if (expired()) { reason_ = ESP_ERR_TIMEOUT; return false; }
      if (length < 0) { reason_ = int32_t(length); retryable_ = true; return false; }
      const int status = esp_http_client_get_status_code(client_);
      if (status == 200 || status == 206) {
        if (headers_.invalidRange || (offset
            ? status != 206 || !ota_transfer::suffix(headers_.range, offset, total, esp_http_client_get_content_length(client_))
            : status != 200 || headers_.range[0])) {
          reason_ = ESP_ERR_INVALID_RESPONSE; return false;
        }
        reason_ = headers_.encoded ? ESP_ERR_NOT_SUPPORTED : ESP_OK;
        return !headers_.encoded;
      }
      reason_ = status;
      if (status != 301 && status != 302 && status != 303 && status != 307 && status != 308) {
        retryable_ = status == 408 || status == 500 || status == 502 || status == 503 || status == 504;
        return false;
      }
      if (!headers_.location[0] || !githubHttps(headers_.location)) return false;
      copy(url, headers_.location); close();
    }
    return false;
  }
public:
  explicit Download(uint32_t deadline) : deadline_(deadline) {}
  ~Download() { close(); }
  void close() { if (client_) { esp_http_client_close(client_); esp_http_client_cleanup(client_); client_ = nullptr; } }
  bool expired() const { return due(uptimeMs(), deadline_); }
  int32_t reason() const { return expired() ? ESP_ERR_TIMEOUT : reason_; }
  unsigned retries() const { return retries_; }
  bool open(const char *source, uint64_t cacheKey, uint32_t offset = 0, uint32_t total = 0) {
    if (openOnce(source, cacheKey, offset, total)) return true;
    close();
    constexpr uint32_t retryDelay = 500;
    if (!retryable_ || timeoutMs() <= int(retryDelay)) return false;
    ESP_LOGW(kTag, "Retrying OTA HTTPS open (reason=%ld)", (long)reason_);
    vTaskDelay(pdMS_TO_TICKS(retryDelay));
    ++retries_;
    const bool opened = openOnce(source, cacheKey, offset, total);
    if (!opened) close();
    return opened;
  }
  int read(void *data, size_t size) {
    const int timeout = timeoutMs();
    if (!timeout) return -ESP_ERR_TIMEOUT;
    esp_http_client_set_timeout_ms(client_, timeout);
    const int count = esp_http_client_read(client_, static_cast<char *>(data), int(size));
    return expired() ? -ESP_ERR_TIMEOUT : count;
  }
  int64_t length() const { return esp_http_client_get_content_length(client_); }
  bool complete() const { return esp_http_client_is_complete_data_received(client_); }
  bool chunked() const { return esp_http_client_is_chunked_response(client_); }
};
bool jsonInteger(cJSON *root, const char *key, uint64_t maximum, uint64_t &value) {
  const cJSON *item = cJSON_GetObjectItemCaseSensitive(root, key);
  if (!cJSON_IsNumber(item) || !std::isfinite(item->valuedouble) || item->valuedouble < 0 ||
      item->valuedouble > double(maximum) || std::floor(item->valuedouble) != item->valuedouble) return false;
  value = uint64_t(item->valuedouble); return true;
}
bool jsonEquals(cJSON *root, const char *key, const char *expected) {
  const cJSON *item = cJSON_GetObjectItemCaseSensitive(root, key);
  return cJSON_IsString(item) && item->valuestring && !std::strcmp(item->valuestring, expected);
}
// Only reads the inactive slot. The bootloader's INVALID/ABORTED decision
// survives reset and power loss, even if the rejected app never ran its code.
esp_err_t checkAutomaticCandidate(uint64_t version, bool &rejected) {
  rejected = false;
  const esp_partition_t *target = esp_ota_get_next_update_partition(nullptr);
  if (!target) return ESP_ERR_NOT_FOUND;
  esp_ota_img_states_t state;
  const esp_err_t lookup = esp_ota_get_state_partition(target, &state);
  if (lookup == ESP_ERR_NOT_FOUND) return ESP_OK; // A fresh slot has no otadata entry.
  if (lookup != ESP_OK) return lookup;
  if (state != ESP_OTA_IMG_INVALID && state != ESP_OTA_IMG_ABORTED) return ESP_OK;
  esp_app_desc_t previous{};
  const esp_err_t read = esp_ota_get_partition_description(target, &previous);
  if (read != ESP_OK) return read;
  uint64_t previousVersion = 0;
  if (!std::memchr(previous.version, 0, sizeof(previous.version)) ||
      !unsignedValue(previous.version, 9007199254740991ULL, previousVersion))
    return ESP_ERR_INVALID_RESPONSE;
  rejected = previousVersion == version;
  return ESP_OK;
}
const char *compareManifest(const ManifestJob &job, const Manifest &manifest,
                            time_t checkedAt, ManifestResult &result) {
  result.compared = true;
  result.comparedEpoch = checkedAt >= 1700000000 ? checkedAt : 0;
  if (manifest.version < job.currentVersion) {
    result.reason = ESP_ERR_INVALID_RESPONSE;
    return "GitHub manifest older than installed firmware";
  }
  result.reason = ESP_OK;
  if (manifest.version == job.currentVersion) { result.upToDate = true; return "Up to date"; }
  if (!job.manual) {
    result.reason = checkAutomaticCandidate(manifest.version, result.rejected);
    if (result.reason != ESP_OK) return "Rejected OTA slot could not be checked";
    if (result.rejected) return "Previously rejected firmware; manual check required to retry";
  }
  result.manifest = manifest;
  result.newer = true;
  return "New firmware verified; waiting for LEDs";
}
ManifestResult fetchManifest(const ManifestJob &job) {
  ManifestResult result;
  Download download(job.deadline);
  const auto finish = [&](const char *status, esp_err_t reason = ESP_ERR_INVALID_RESPONSE) {
    copy(result.status, status);
    result.reason = reason;
    result.retries = download.retries();
    result.elapsed = uptimeMs() - (job.deadline - kManifestBudgetMs);
    return result;
  };
  // GitHub's raw CDN can serve cached content even with Cache-Control: no-cache.
  // Give each manifest check its own key, including immediately after a reboot.
  const uint64_t nonceHigh = esp_random();
  const uint64_t nonce = (nonceHigh << 32) | esp_random();
  if (!download.open(job.url, nonce))
    return finish(download.expired() ? "Manifest timed out" : "Manifest HTTPS request failed", download.reason());
  if (download.length() > 4096) return finish("Manifest exceeds 4096 bytes");
  char body[4097]; size_t used = 0;
  for (;;) {
    const int count = download.read(body + used, sizeof(body) - 1 - used);
    if (download.expired()) return finish("Manifest timed out", ESP_ERR_TIMEOUT);
    if (count < 0) return finish("Manifest read failed", count);
    if (!count) break;
    if (std::memchr(body + used, 0, count)) return finish("Manifest contains binary data");
    used += size_t(count);
    if (used == sizeof(body) - 1) return finish("Manifest too large");
  }
  if (!download.complete()) return finish("Manifest incomplete");
  // The body is complete and local: release TLS/socket allocations before
  // allocating the JSON tree. close() is idempotent with the RAII destructor.
  download.close();
  body[used] = 0;
  const char *end = nullptr; cJSON *json = cJSON_ParseWithLengthOpts(body, used + 1, &end, true);
  if (!json) return finish("Manifest JSON invalid");
  uint64_t version = 0, size = 0, pin = 0, fps = 0;
  const cJSON *hash = cJSON_GetObjectItemCaseSensitive(json, "sha256");
  bool valid = job.partitionSize && jsonEquals(json, "board", "esp32-s3-n16r8") && jsonEquals(json, "appProject", "led_forge_s3") &&
      jsonEquals(json, "compression", "none") && jsonEquals(json, "ledTransport", "rmt-dma") && jsonEquals(json, "firmwareUrl", kFirmwareUrl) &&
      jsonInteger(json, "ledDataPin", 48, pin) && pin == PROJECT_DATA_PIN && pin == 18 &&
      jsonInteger(json, "targetFps", 1000, fps) && fps == PROJECT_FPS && fps == 30 &&
      jsonInteger(json, "version", 9007199254740991ULL, version) &&
      jsonInteger(json, "size", job.partitionSize, size) && size >= sizeof(esp_image_header_t) + sizeof(esp_image_segment_header_t) + sizeof(esp_app_desc_t) &&
      cJSON_IsString(hash) && hash->valuestring && std::strlen(hash->valuestring) == 64;
  Manifest manifest;
  if (valid) for (size_t i = 0; i < 32; ++i) {
    const int high = hexDigit(hash->valuestring[i * 2]), low = hexDigit(hash->valuestring[i * 2 + 1]);
    if (high < 0 || low < 0) { valid = false; break; }
    manifest.sha[i] = uint8_t((high << 4) | low);
  }
  cJSON_Delete(json);
  if (download.expired()) return finish("Manifest timed out", ESP_ERR_TIMEOUT);
  if (!valid) return finish("Manifest does not match this S3 image");
  manifest.version = version; manifest.size = size;
  const char *status = compareManifest(job, manifest, std::time(nullptr), result);
  return finish(status, result.reason);
}
void manifestTask(void *) {
  ManifestJob job;
  for (;;) {
    if (xQueueReceive(manifestJobs, &job, portMAX_DELAY) != pdTRUE) continue;
    const ManifestResult result = fetchManifest(job);
    xQueueOverwrite(manifestResults, &result);
  }
}
void serviceManifestResults() {
  ManifestResult result;
  if (xQueueReceive(manifestResults, &result, 0) != pdTRUE) return;
  model.manifestBusy = false; otaMessage(result.status);
  if (result.compared) model.otaCheckedAt = result.comparedEpoch;
  if (!result.newer && !result.upToDate && !result.rejected)
    reportOtaFailure(OtaPhase::Manifest, result.reason, result.elapsed, result.retries);
  if (result.newer) { model.manifest = result.manifest; model.manifestReady = true; }
  else model.otaAt = maintenanceClockMs() + (result.upToDate || result.rejected ? kOtaInterval : 60000);
}
bool startManifestWorker() {
  return xTaskCreatePinnedToCore(manifestTask, "manifest", 16384, nullptr, 2, nullptr, 0) == pdPASS;
}
void queueManifestCheck() {
  if (model.manifestBusy || model.manifestReady || model.restarting ||
      model.control.maintenance != Maintenance::None) return;
  if (air_alert::busy() || !backgroundTlsReady()) { model.otaAt = maintenanceClockMs() + 5000; return; }
  if (!model.manifestWorkerReady) model.manifestWorkerReady = startManifestWorker();
  const bool manual = model.manualCheckUntil != 0;
  model.updateRequested = false;
  model.manualCheckUntil = 0;
  model.otaAt = maintenanceClockMs() + 60000;
  if (!model.manifestWorkerReady) { otaMessage("Manifest worker unavailable"); return; }
  const esp_partition_t *partition = esp_ota_get_next_update_partition(nullptr);
  if (!partition) { otaMessage("No OTA partition available"); return; }
  ManifestJob job; copy(job.url, PROJECT_OTA_MANIFEST_URL); job.partitionSize = partition->size;
  job.manual = manual;
  const uint32_t started = uptimeMs();
  job.deadline = started + kManifestBudgetMs;
  if (xQueueSend(manifestJobs, &job, 0) != pdTRUE) { otaMessage("Manifest worker busy"); return; }
  model.otaDeadline = started + kOtaCycleMs;
  model.manifestBusy = true; model.otaAt = maintenanceClockMs() + kOtaInterval;
  otaMessage("Checking S3 firmware manifest");
}
bool imageDescriptor(const uint8_t *data, size_t size) {
  constexpr size_t offset = sizeof(esp_image_header_t) + sizeof(esp_image_segment_header_t);
  if (size < offset + sizeof(esp_app_desc_t)) return false;
  esp_image_header_t header; esp_app_desc_t app;
  std::memcpy(&header, data, sizeof(header)); std::memcpy(&app, data + offset, sizeof(app));
  if (header.magic != ESP_IMAGE_HEADER_MAGIC || header.chip_id != ESP_CHIP_ID_ESP32S3 || !header.segment_count ||
      app.magic_word != ESP_APP_DESC_MAGIC_WORD || !std::memchr(app.project_name, 0, sizeof(app.project_name)) ||
      std::strcmp(app.project_name, "led_forge_s3") || !std::memchr(app.version, 0, sizeof(app.version))) return false;
  uint64_t version;
  return unsignedValue(app.version, 9007199254740991ULL, version) && version == model.manifest.version;
}
bool otaVisualAcknowledged() {
  return model.control.maintenance == Maintenance::Ota && model.control.otaVisualSequence &&
      !model.control.otaVisualAnimate &&
      model.render.maintenanceEpoch == model.control.maintenanceEpoch &&
      model.render.otaVisualSequence == model.control.otaVisualSequence &&
      model.render.quiescent && model.render.ledError == 0;
}
void beginOtaVisualAnimation(uint8_t percent) {
  if (model.control.maintenance != Maintenance::Ota || model.otaVisualTimedOut) return;
  ++model.control.otaVisualSequence;
  if (!model.control.otaVisualSequence) ++model.control.otaVisualSequence;
  model.control.otaVisualPercent = std::min(percent, uint8_t(99));
  model.control.otaVisualAnimate = true;
  model.control.on = scheduledOn();
  // Only network reads may overlap repeated LED transfers; no flash calls here.
  xQueueOverwrite(controlQueue, &model.control);
  publishView();
}
bool requestOtaVisual(uint8_t percent) {
  if (model.control.maintenance != Maintenance::Ota || model.otaVisualTimedOut) return false;
  ++model.control.otaVisualSequence;
  if (!model.control.otaVisualSequence) ++model.control.otaVisualSequence;
  model.control.otaVisualPercent = std::min(percent, uint8_t(100));
  model.control.otaVisualAnimate = false;
  model.control.on = scheduledOn();
  // Retain brightness and avoid updateControl's broader state work during OTA.
  xQueueOverwrite(controlQueue, &model.control);
  publishView();
  const uint32_t started = uptimeMs();
  for (;;) {
    const uint32_t elapsed = uptimeMs() - started;
    if (elapsed >= kOtaVisualAckMs) break;
    RenderStatus render;
    const uint32_t remaining = kOtaVisualAckMs - elapsed;
    if (xQueueReceive(renderStatusQueue, &render, pdMS_TO_TICKS(std::min(remaining, uint32_t(10)))) == pdTRUE) {
      model.render = render;
      if (otaVisualAcknowledged()) return true;
    }
    // Yield even when stale status reports keep the queue readable (idle watchdog).
    if (uptimeMs() - started < kOtaVisualAckMs) vTaskDelay(1);
  }
  // A delayed stop request can still start DMA. Keep maintenance sealed and
  // forbid flash operations until this exact request is acknowledged.
  model.otaVisualTimedOut = true;
  model.otaRecoveryAt = uptimeMs() + kOtaRecoveryMs;
  ++model.maintenanceTimeouts;
  otaMessage("OTA visual ACK timed out; waiting for renderer recovery");
  reportOtaFailure(OtaPhase::Renderer, model.render.ledError ? model.render.ledError : ESP_ERR_TIMEOUT,
                   otaElapsed());
  return false;
}

void reportOtaDeadline() {
  otaMessage("OTA cycle timed out");
  ESP_LOGW(kTag, "OTA deadline at %lu/%lu bytes", (unsigned long)model.otaDone, (unsigned long)model.otaTotal);
  reportOtaFailure(OtaPhase::Deadline, ESP_ERR_TIMEOUT, otaElapsed());
}

void restartForOta() {
  otaMessage("Firmware verified; restarting");
  vTaskDelay(pdMS_TO_TICKS(300));
  esp_restart();
}

void installFirmware() {
  Download download(model.otaDeadline);
  struct Measurement {
    Download &transfer;
    ota_metrics::Sample sample{};
    void save() {
      sample.elapsed = otaElapsed();
      sample.bytes = model.otaDone;
      sample.retries = transfer.retries();
      ota_metrics::save(sample);
    }
    ~Measurement() { save(); }
  } measurement{download};
  auto &stats = measurement.sample;
  stats.version = model.manifest.version;
  stats.total = model.manifest.size;
  model.otaDone = 0;
  model.otaTotal = model.manifest.size;
  OtaPhase phase = OtaPhase::Image;
  const auto fail = [&](const char *status, int32_t reason) {
    otaMessage(status);
    reportOtaFailure(phase, reason, otaElapsed(), download.retries());
    ESP_LOGW(kTag, "OTA stopped after %lu/%lu bytes", (unsigned long)model.otaDone, (unsigned long)model.otaTotal);
  };
  if (otaExpired()) return reportOtaDeadline();
  // The preview worker has drained. Free HTTPD's memory and sockets before
  // allocating TLS. The owner restores HTTPD after the renderer release ACK.
  if (model.http) {
    const esp_err_t result = httpd_stop(model.http);
    if (result != ESP_OK) return fail("HTTP server could not drain before OTA", result);
    model.http = nullptr;
    model.httpReady = false;
    model.httpRetryAt = uptimeMs();
  }
  // Accumulate a whole progress window in external memory while the renderer runs.
  // Keep the flash bounce buffer in internal task memory for cache-disabled writes.
  size_t capacity = ota_transfer::windowBytes;
  std::unique_ptr<uint8_t, decltype(&heap_caps_free)> window(nullptr, heap_caps_free);
  for (; capacity >= 8192; capacity /= 2) {
    window.reset(static_cast<uint8_t *>(heap_caps_malloc(capacity, MALLOC_CAP_SPIRAM | MALLOC_CAP_8BIT)));
    if (window) break;
  }
  if (!window) return fail("OTA staging memory unavailable", ESP_ERR_NO_MEM);
  {
    ota_metrics::Timer timer(stats.network);
    if (!download.open(kFirmwareUrl, model.manifest.version)) {
      if (otaExpired()) return reportOtaDeadline();
      return fail("Firmware HTTPS request failed", download.reason());
    }
  }
  if (download.length() >= 0 && uint64_t(download.length()) != model.manifest.size)
    return fail("Firmware length mismatch", ESP_ERR_INVALID_SIZE);
  int readError = ESP_FAIL;
  unsigned resumes = 0;
  const auto receive = [&](size_t bytes) {
    ota_metrics::Timer timer(stats.network);
    return ota_transfer::fill(window.get(), bytes, model.otaDone, resumes,
      [&](uint8_t *out, size_t wanted) {
        const int n = download.read(out, wanted);
        if (n <= 0) readError = n ? n : ESP_ERR_INVALID_SIZE;
        return n;
      },
      [&](uint32_t offset, unsigned attempt) {
        if (otaExpired()) return false;
        download.close();
        ESP_LOGW(kTag, "OTA reconnect %u at %u", attempt, unsigned(offset));
        // The usual Wi-Fi owner is executing this transfer synchronously.
        // Pump its event queue here so a lost association can actually recover.
        const uint32_t start = uptimeMs();
        do {
          vTaskDelay(pdMS_TO_TICKS(100));
          if (otaExpired()) return false;
          serviceWifi();
        } while (uptimeMs()-start < 300u*attempt ||
                 (!model.connected && uptimeMs()-start < 30000u));
        if (!model.connected || otaExpired()) { readError = ESP_ERR_TIMEOUT; return false; }
        if (!download.open(kFirmwareUrl, model.manifest.version, offset, model.otaTotal)) {
          readError = download.reason(); return false;
        }
        ++stats.resumes;
        return true;
      });
  };
  size_t count = std::min(capacity, size_t(model.otaTotal));
  if (!receive(count)) return fail("Firmware header transfer failed", readError);
  if (!imageDescriptor(window.get(), count))
    return fail("Application descriptor or S3 chip mismatch", ESP_ERR_INVALID_RESPONSE);
  const esp_partition_t *partition = esp_ota_get_next_update_partition(nullptr);
  if (!partition || model.manifest.size > partition->size)
    return fail("OTA partition too small", ESP_ERR_INVALID_SIZE);
  struct Hash {
    psa_hash_operation_t operation = PSA_HASH_OPERATION_INIT;
    ~Hash() { psa_hash_abort(&operation); }
  } hash;
  psa_status_t hashResult = psa_crypto_init();
  if (hashResult == PSA_SUCCESS) hashResult = psa_hash_setup(&hash.operation, PSA_ALG_SHA_256);
  if (hashResult != PSA_SUCCESS) return fail("SHA-256 unavailable", hashResult);
  struct OtaHandle {
    esp_ota_handle_t handle = 0;
    ~OtaHandle() {
      // Pinned ESP-IDF 6.0.1 only unlinks and frees RAM in esp_ota_abort.
      // This also covers begin returning an erase error after assigning a handle.
      if (handle) {
        const esp_err_t result = esp_ota_abort(handle);
        if (result != ESP_OK) ESP_LOGE(kTag, "OTA handle cleanup failed: %s", esp_err_to_name(result));
      }
    }
  } image;
  if (otaExpired()) return reportOtaDeadline();
  const auto park = [&](uint8_t percent) {
    ota_metrics::Timer timer(stats.renderer);
    return requestOtaVisual(percent);
  };
  if (!park(0)) return;
  if (otaExpired()) return reportOtaDeadline();
  esp_err_t result;
  {
    ota_metrics::Timer timer(stats.erase);
    result = esp_ota_begin(partition, model.manifest.size, &image.handle);
  }
  if (result != ESP_OK) return fail("OTA partition initialization failed", result);
  phase = OtaPhase::Transfer;
  alignas(4) std::array<uint8_t, 4096> buffer;
  uint8_t shownPercent = 0;
  uint32_t yielded = uptimeMs();
  while (model.otaDone < model.otaTotal) {
    if (otaExpired()) return reportOtaDeadline();
    {
      ota_metrics::Timer timer(stats.validation);
      hashResult = psa_hash_update(&hash.operation, window.get(), count);
    }
    if (hashResult != PSA_SUCCESS) return fail("Firmware SHA-256 update failed", hashResult);
    {
      ota_metrics::Timer timer(stats.flash);
      for (size_t pos = 0; pos < count;) {
        if (otaExpired()) return reportOtaDeadline();
        const size_t n = std::min(buffer.size(), count-pos);
        std::memcpy(buffer.data(), window.get()+pos, n);
        result = esp_ota_write(image.handle, buffer.data(), n);
        if (result != ESP_OK) return fail("Firmware flash write failed", result);
        model.otaDone += n;
        pos += n;
        if (uptimeMs()-yielded >= 20) { vTaskDelay(1); yielded = uptimeMs(); }
      }
    }
    if (model.otaDone == model.otaTotal) break;
    const uint8_t percent = uint8_t(uint64_t(model.otaDone) * 100 / model.otaTotal);
    if (percent != shownPercent) beginOtaVisualAnimation(percent);
    count = std::min(capacity, size_t(model.otaTotal - model.otaDone));
    const bool filled = receive(count);
    // Revoke the grant even on a failed read. No flash operation before the exact RMT ACK.
    if (percent != shownPercent && !park(percent)) return;
    shownPercent = percent;
    if (otaExpired()) return reportOtaDeadline();
    if (!filled) return fail("Firmware transfer incomplete", readError);
  }
  if (otaExpired()) return reportOtaDeadline();
  // With an exact Content-Length, the complete HTTP body is already framed.
  // A chunked response can still have buffered extra data or a pending terminator.
  if (download.chunked() || !download.complete()) {
    const int extra = download.read(buffer.data(), 1);
    if (otaExpired()) return reportOtaDeadline();
    if (extra != 0 || !download.complete())
      return fail("Firmware transfer length or framing invalid", extra < 0 ? extra : ESP_ERR_INVALID_SIZE);
  }
  download.close();
  phase = OtaPhase::Validation;
  if (shownPercent != 99 && !park(99)) return;
  {
    ota_metrics::Timer timer(stats.validation);
    otaMessage("Firmware received; verifying image");
    uint8_t digest[32]; size_t digestSize = 0;
    hashResult = psa_hash_finish(&hash.operation, digest, sizeof(digest), &digestSize);
    if (hashResult != PSA_SUCCESS || digestSize != sizeof(digest) || std::memcmp(digest, model.manifest.sha, sizeof(digest)))
      return fail("Firmware SHA-256 verification failed", hashResult == PSA_SUCCESS ? ESP_ERR_INVALID_CRC : hashResult);
    // esp_ota_end performs the SDK's complete image/chip/signature checks.
    if (otaExpired()) return reportOtaDeadline();
    result = esp_ota_end(image.handle);
    image.handle = 0; // esp_ota_end consumes the handle on either outcome.
    if (result != ESP_OK) return fail("SDK image validation failed", result);
    if (otaExpired()) return reportOtaDeadline();
    esp_app_desc_t description{};
    result = esp_ota_get_partition_description(partition, &description);
    if (result != ESP_OK) return fail("Boot partition descriptor read failed", result);
    if (std::strncmp(description.project_name, "led_forge_s3", sizeof(description.project_name)))
      return fail("Boot partition project mismatch", ESP_ERR_INVALID_RESPONSE);
    if (otaExpired()) return reportOtaDeadline();
    phase = OtaPhase::BootSelection;
    result = esp_ota_set_boot_partition(partition);
    if (result != ESP_OK) return fail("Boot partition selection failed", result);
  }
  model.otaBootSelected = true;
  stats.selected = 1;
  if (park(100)) { measurement.save(); restartForOta(); }
}

void requestMaintenance(Maintenance kind) {
  // Reuse the network task's protection, or acquire it for a direct request.
  RecoveryOwner recoveryOwner(true); if (!recoveryOwner) return;
  if (model.releasePending || model.control.maintenance != Maintenance::None) return;
  if (kind == Maintenance::Persist) {
    if (!web_auth::tryMaintenance()) return;
  } else web_auth::setMaintenance(true);
  previewStreamSealed.store(true);
  model.control.otaVisualSequence = 0; model.control.otaVisualPercent = 0;
  model.control.otaVisualAnimate = false;
  model.otaBootSelected = false;
  model.control.maintenance = kind; ++model.control.maintenanceEpoch;
  if (!model.control.maintenanceEpoch) ++model.control.maintenanceEpoch;
  model.maintenanceAt = uptimeMs(); updateControl(); publishView();
}
void releaseMaintenance() {
  if (model.otaVisualTimedOut) return;
  model.control.otaVisualSequence = 0; model.control.otaVisualPercent = 0;
  model.control.otaVisualAnimate = false;
  model.control.maintenance = Maintenance::None;
  // Keep the old epoch until Core 1 explicitly reports that it resumed.
  model.releasePending = true; model.releaseAt = uptimeMs(); updateControl(); publishView();
  previewStreamSealed.store(false);
  web_auth::setMaintenance(false);
}
bool acknowledged() {
  return model.render.quiescent &&
      model.render.maintenanceEpoch == model.control.maintenanceEpoch;
}
void refreshStationAfterSave() {
  if (!model.wifiChanged) return;
  model.wifiChanged = false;
  model.wifiRecovery.manual(uptimeMs());
  recoveryManualUntil.store(maintenanceClockMs() + recovery::manualGraceMs);
  esp_wifi_disconnect(); model.connected = false; model.stationConnecting = false; model.stationAttempts = 0;
  model.setupApCheckAt = uptimeMs();
  copy(model.control.ip, "192.168.4.1");
  if (!stationConfig()) message("Wi-Fi settings saved; radio configuration failed.");
  model.stationRetryAt = uptimeMs() + 500;
}
bool commandsSealedForOta() {
  if (xSemaphoreTake(viewMutex, pdMS_TO_TICKS(20)) != pdTRUE) return false;
  sharedView.control.maintenance = Maintenance::Ota;
  const bool pending = uxQueueMessagesWaiting(commandQueue) != 0;
  xSemaphoreGive(viewMutex);
  return !pending;
}
void discardBlockedTelemetry() {
  TelemetryRequest request;
  for (unsigned i = 0; i < 4 && xQueueReceive(telemetryQueue, &request, 0) == pdTRUE; ++i) {
    TelemetryReply reply{}; reply.id = request.id;
    xQueueSend(telemetryReplies, &reply, 0);
  }
  if (model.udp < 0) return;
  char bytes[161];
  // Never stamp datagrams buffered during a long flash transfer as fresh activity.
  for (unsigned i = 0; i < 64; ++i) if (recv(model.udp, bytes, sizeof(bytes), MSG_DONTWAIT) < 0) return;
  // A sustained flood cannot prolong the handoff; recreating the socket drops its queue.
  close(model.udp); model.udp = -1; initializeUdp();
}
const char *bootConfirmationBlocker() {
  if (!model.nvsReady) return "OTA confirmation: NVS unavailable";
  if (!std::strcmp(webFilesVersion(), "unavailable")) return "OTA confirmation: web files unavailable";
  if (!model.wifiReady) return "OTA confirmation: Wi-Fi initialization failed";
  if (!model.httpReady) return "OTA confirmation: HTTP server unavailable";
  if (model.udp < 0) return "OTA confirmation: UDP socket unavailable";
  if (!model.render.watchdogReady) return "OTA confirmation: renderer watchdog unavailable";
  if (!model.render.assetsReady) return "OTA confirmation: render assets unavailable";
  if (model.render.ledError) return "OTA confirmation: LED output failed";
  if (!model.render.frames) return "OTA confirmation: no rendered frame";
  return nullptr;
}
bool bootConfirmationHealthy() {
  return bootConfirmationBlocker() == nullptr;
}
void observeConfirmationMemorial(uint32_t now) {
  if (!model.confirmationPending || model.confirmationSawMemorial || !model.control.memorialScheduled ||
      due(now, model.confirmationDeadline) || !bootConfirmationHealthy() ||
      model.confirmationSettingsFailed || model.confirmationSaveError) return;
  // Freeze the monotonic end on first observation. Wall-clock corrections,
  // repeated schedule events and a stuck renderer cannot renew this grace.
  const uint32_t scheduledEnd = model.control.memorialStartedAt + model.control.memorialDurationMs;
  const int32_t remaining = int32_t(scheduledEnd - now);
  const uint32_t hold = remaining > 0 ? std::min(uint32_t(remaining),
      memorial::kPreparationMs + memorial::kMinuteMs) : 0;
  model.confirmationSawMemorial = true;
  model.confirmationAfterMemorial = now + hold + kMaintenanceTimeout;
}
bool confirmationExpired(uint32_t now) {
  return due(now, model.confirmationDeadline) && (!model.confirmationSawMemorial ||
      due(now, model.confirmationAfterMemorial) || !bootConfirmationHealthy());
}
void rejectPendingBoot(const char *status, esp_err_t reason) {
  const char *cause = status;
  int32_t detail = reason;
  if (!status) {
    if (const char *blocked = bootConfirmationBlocker()) {
      cause = blocked;
      if (model.render.ledError) detail = model.render.ledError;
    } else if (model.confirmationSettingsFailed) {
      cause = "OTA confirmation: settings persistence failed";
      detail = ESP_FAIL;
    } else if (model.confirmationSaveError) {
      cause = "OTA confirmation: OTA metadata commit failed";
      detail = model.confirmationSaveError;
    } else if (previewStreamBusy.load()) {
      cause = "OTA confirmation: preview did not drain before deadline";
    } else if (model.control.maintenance == Maintenance::Persist && !acknowledged()) {
      cause = "OTA confirmation: renderer did not acknowledge maintenance";
    } else {
      cause = "OTA confirmation: maintenance window did not complete before deadline";
    }
  }
  diagnostic_persistence::retainOtaRejection(PROJECT_FIRMWARE_VERSION, cause, reason, detail);
  // Older fallback images can already read the archive. Otherwise leave the
  // RTC copy intact for the next image that knows the mailbox layout.
  if (!model.loops || (!model.control.memorialScheduled && !model.render.memorialTransition &&
      model.control.maintenance != Maintenance::None &&
      acknowledged() && !model.render.ledError && !previewStreamBusy.load()))
    diagnostic_persistence::archiveOtaRejection(maintenanceClockMs());
  otaMessage(cause);
  reportOtaFailure(OtaPhase::BootConfirmation, reason,
                   uptimeMs() - (model.confirmationDeadline - kBootConfirmationMs));
  ESP_LOGE(kTag, "Pending OTA boot rejected: nvs=%d wifi=%d http=%d udp=%d watchdog=%d assets=%d frames=%lu led_error=%ld",
           model.nvsReady, model.wifiReady, model.httpReady, model.udp >= 0,
           model.render.watchdogReady, model.render.assetsReady,
           (unsigned long)model.render.frames, (long)model.render.ledError);
  // On reset, the rollback-enabled bootloader expires PENDING_VERIFY. This
  // path never writes OTA metadata while renderer quiescence is unknown.
  esp_restart();
}

void serviceMaintenance() {
  const uint32_t now = uptimeMs();
  // A click gets first chance at TLS this loop. While admission is deferred,
  // the existing poller runs normally, including in low-memory conditions.
  model.updateRequested = false;
  if (model.manualCheckUntil && maintenanceClockMs() >= model.manualCheckUntil) {
    model.manualCheckUntil = 0;
    model.otaAt = maintenanceClockMs() + 60000;
    otaMessage("Manual update check expired before it could start");
  }
  RecoveryOwner recoveryOwner; if (!recoveryOwner) return;
  observeConfirmationMemorial(now);
  if (model.confirmationPending && confirmationExpired(now)) {
    rejectPendingBoot(nullptr, ESP_ERR_TIMEOUT);
    return;
  }
  if (model.otaVisualTimedOut) {
    if (!otaVisualAcknowledged()) {
      if (!due(now, model.otaRecoveryAt)) return;
      reportOtaFailure(OtaPhase::Recovery, model.render.ledError ? model.render.ledError : ESP_ERR_TIMEOUT,
                       otaElapsed());
      otaMessage(model.otaBootSelected ? "OTA completion frame unavailable; booting verified image" :
                                        "OTA renderer failed to stop; restarting current firmware");
      // The install stack already released the handle. Keep the renderer
      // sealed and reset without further flash calls or issuing a release.
      esp_restart();
      return;
    }
    if (model.otaBootSelected) { restartForOta(); return; }
    model.otaVisualTimedOut = false;
    otaMessage("OTA cancelled after renderer acknowledged stop");
    model.manifestReady = false; model.otaAt = maintenanceClockMs() + 60000;
    releaseMaintenance(); return;
  }
  if (model.releasePending) {
    if (!model.render.quiescent && model.render.maintenanceEpoch == model.control.maintenanceEpoch) {
      model.releasePending = false;
    } else {
      if (now - model.releaseAt >= kMaintenanceTimeout) {
        ++model.maintenanceTimeouts;
        diagnostic_log::Snapshot failure;
        failure.elapsed_ms = now - model.releaseAt;
        failure.reason = model.render.ledError ? model.render.ledError : ESP_ERR_TIMEOUT;
        diagnostics::event(diagnostics::Level::Error, diagnostics::Module::System, uint16_t(0x0102), failure);
        ESP_LOGE(kTag, "Renderer did not acknowledge maintenance release; restarting");
        if (model.confirmationPending)
          rejectPendingBoot("OTA confirmation: renderer did not acknowledge maintenance release", failure.reason);
        else esp_restart();
      }
      return;
    }
  }
  if (model.recoveryRestart && (model.connected || model.memorial.active ||
      model.control.memorialActive || model.control.memorialScheduled || model.render.memorialTransition || model.wifiChanged)) {
    model.restarting = model.recoveryRestart = false;
    if (model.control.maintenance == Maintenance::Restart) releaseMaintenance();
    return;
  }
  if (model.manifestReady && due(now, model.otaDeadline)) {
    reportOtaDeadline();
    model.manifestReady = false; model.otaAt = maintenanceClockMs() + 60000;
    if (model.control.maintenance == Maintenance::Ota) releaseMaintenance();
    return;
  }
  const bool memorialFlashHold = model.control.memorialScheduled || (model.confirmationPending &&
      model.confirmationSawMemorial && !model.memorial.manual && model.render.memorialTransition);
  if (model.confirmationPending && memorialFlashHold && model.control.maintenance == Maintenance::Persist) {
    // The previous loop may have admitted a barrier just before preparation.
    // Release it even if the acknowledgment arrived in this loop.
    releaseMaintenance();
    return;
  }
  if (model.control.maintenance != Maintenance::None) {
    if (!acknowledged() || previewStreamBusy.load()) {
      if (now - model.maintenanceAt >= kMaintenanceTimeout) {
        ++model.maintenanceTimeouts; message("Renderer/preview maintenance was not acknowledged; no flash write occurred.");
        diagnostic_log::Snapshot failure; failure.elapsed_ms = now - model.maintenanceAt;
        diagnostics::event(diagnostics::Level::Warning, diagnostics::Module::System, uint16_t(0x0102), failure);
        model.persistRetryAt = maintenanceClockMs() + 5000; model.otaAt = maintenanceClockMs() + 60000;
        model.manifestReady = false;
        if (model.control.maintenance == Maintenance::Restart) model.restarting = false;
        releaseMaintenance();
      }
      return;
    }
    switch (model.control.maintenance) {
      case Maintenance::Persist: {
        bool saved = !model.dirty || saveSettings();
        if (saved) refreshStationAfterSave();
        saved = saveWeekly() && saved;
        saved = daily_runtime::persist() && saved;
        saved = saveMemorialSettings() && saved;
        saved = saveAirAlertSettings() && saved;
        saved = saveExternalLight() && saved;
        saved = saveBuzzerVolume() && saved;
        saved = saveSkyColors() && saved;
        saved = persistChat() && saved;
        saved = web_auth::persist() && saved;
        const int64_t archiveNow = maintenanceClockMs();
        if (diagnostic_persistence::due(archiveNow, model.restarting || model.manifestReady))
          diagnostic_persistence::flush(archiveNow);
        if (model.confirmationPending) model.confirmationSettingsFailed = !saved;
        if (!saved) diagnostics::event(diagnostics::Level::Error, diagnostics::Module::System, uint16_t(0x0101));
        if (model.confirmationPending && confirmationExpired(uptimeMs())) {
          rejectPendingBoot(nullptr, ESP_ERR_TIMEOUT);
          return;
        }
        if (model.confirmationPending && saved && bootConfirmationHealthy()) {
          const esp_err_t result = esp_ota_mark_app_valid_cancel_rollback();
          if (result == ESP_OK) {
            model.confirmationPending = false;
            otaMessage("OTA boot confirmed");
          } else {
            model.confirmationSaveError = result;
            message("Boot confirmation could not be persisted.");
            reportOtaFailure(OtaPhase::BootConfirmation, result,
                             uptimeMs() - (model.confirmationDeadline - kBootConfirmationMs));
            saved = false;
          }
        }
        model.persistRetryAt = saved ? 0 : maintenanceClockMs() + 5000; releaseMaintenance(); break;
      }
      case Maintenance::Ota:
        if (model.dirty || model.weeklyDirty || model.lifetimeDirty || daily_runtime::dirty() || model.memorialDirty || model.airDirty || model.lightDirty || model.buzzerDirty || model.skyColorsDirty || (web_auth::pendingSave() || chatSavePending()) || web_auth::busy() || model.restarting || model.control.memorialActive || model.control.memorialScheduled || model.render.memorialTransition) { releaseMaintenance(); break; }
        if (!model.render.assetsReady || model.render.ledError) {
          otaMessage("OTA refused: renderer unhealthy"); model.manifestReady = false; releaseMaintenance(); break;
        }
        // Let active handlers finish before calling the synchronous HTTPD stop.
        if (!commandsSealedForOta() || activeHandlers.load()) {
          if (now - model.maintenanceAt >= kMaintenanceTimeout) {
            otaMessage("OTA cancelled: commands or HTTP requests did not drain");
            reportOtaFailure(OtaPhase::Image, ESP_ERR_TIMEOUT, otaElapsed());
            model.manifestReady = false; model.otaAt = maintenanceClockMs() + 60000;
            releaseMaintenance();
          }
          return;
        }
        installFirmware();
        discardBlockedTelemetry();
        if (model.otaVisualTimedOut) return;
        model.manifestReady = false; model.otaAt = maintenanceClockMs() + 60000; releaseMaintenance(); break;
      case Maintenance::Restart:
        if (model.dirty || model.weeklyDirty || model.lifetimeDirty || daily_runtime::dirty() || model.memorialDirty || model.airDirty || model.lightDirty || model.buzzerDirty || model.skyColorsDirty || (web_auth::pendingSave() || chatSavePending())) { releaseMaintenance(); break; }
        if (!activeHandlers.load() && !web_auth::busy() && !uxQueueMessagesWaiting(commandQueue)) esp_restart();
        else if (now - model.maintenanceAt >= kMaintenanceTimeout) {
          model.restarting = false; ++model.maintenanceTimeouts;
          message("Restart cancelled: HTTP requests did not drain. Please retry.");
          releaseMaintenance();
        }
        break;
      case Maintenance::None: break;
    }
    return;
  }
  if (model.restarting && activeHandlers.load() && now - model.restartAt >= kMaintenanceTimeout) {
    model.restarting = false; ++model.maintenanceTimeouts;
    message("Restart cancelled: HTTP requests remained busy. Please retry.");
    releaseMaintenance();
    return;
  }
  // Defer new flash barriers from the scheduled close through the memorial minute.
  if (air_alert::busy() || memorialFlashHold) return;
  const int64_t maintenanceNow = maintenanceClockMs();
  if (maintenanceNow >= model.persistRetryAt && (
      (model.dirty && now - model.dirtyAt >= 300) || (web_auth::pendingSave() || chatSavePending()) ||
      diagnostic_persistence::due(maintenanceNow, model.restarting || model.manifestReady) ||
      daily_runtime::due(now, model.restarting || model.manifestReady) ||
      model.memorialDirty || model.skyColorsDirty || model.airDirty || model.lightDirty ||
      (model.buzzerDirty && now - model.buzzerDirtyAt >= 300) ||
      ((model.weeklyDirty || model.lifetimeDirty) && (now - model.weeklySavedAt >= 300000 || model.restarting || model.manifestReady)) ||
      (model.confirmationPending && bootConfirmationHealthy()))) {
    requestMaintenance(Maintenance::Persist); return;
  }
  if (model.confirmationPending) return;
  if (model.restarting) {
    if (!model.dirty && !model.weeklyDirty && !model.lifetimeDirty && !daily_runtime::dirty() && !model.memorialDirty && !model.airDirty && !model.lightDirty && !model.buzzerDirty && !model.skyColorsDirty && !(web_auth::pendingSave() || chatSavePending()) && !web_auth::busy() && now - model.restartAt >= 1500 && !activeHandlers.load()) requestMaintenance(Maintenance::Restart);
    return;
  }
  if (model.manifestReady && !model.dirty && !model.weeklyDirty && !model.lifetimeDirty && !daily_runtime::dirty() && !model.memorialDirty && !model.airDirty && !model.lightDirty && !model.buzzerDirty && !model.skyColorsDirty && !(web_auth::pendingSave() || chatSavePending()) && !web_auth::busy() && !model.control.memorialActive && !model.control.memorialScheduled && !model.render.memorialTransition) { requestMaintenance(Maintenance::Ota); return; }
  if (!model.connected || model.dirty || !model.render.assetsReady || model.render.ledError) return;
  if (maintenanceNow >= model.otaAt && (model.control.on || model.manualCheckUntil)) queueManifestCheck();
}
} // namespace
