#pragma once

#include <cstddef>
#include <cstdint>
#include "freertos/FreeRTOS.h"
#include "freertos/queue.h"
#include "freertos/task.h"
#include "project_config.hpp"
#include "quota_provider.hpp"

constexpr size_t kAgentCapacity = 12;
// Transport cadence is independent of the authored 30 Hz effect clock.
constexpr uint32_t OUTPUT_FPS = 27;
enum class Maintenance : uint8_t { None, Persist, Ota, Restart };

struct AgentInput {
  uint32_t clientId = 0;
  uint32_t rgb = 0;
  uint32_t seenAt = 0;
  int16_t remaining = -1;
  uint8_t activity = 0;
  bool sourceActivityKnown = false;
  uint32_t sourceActivityAt = 0;
  uint8_t codexActivity = 0;
  uint8_t claudeActivity = 0;
  bool present = false;
  bool quotaForPairedAccount = false;
  char name[49] = {};
};

struct ControlFrame {
  quota_provider::Provider quotaProvider = quota_provider::Provider::Codex;
  quota_provider::Snapshot codexQuota, claudeQuota;
  uint32_t codexSkyColor = 0x5089cc;
  uint32_t claudeSkyColor = 0xff8039;
  uint8_t quotaRotationMinutes = 5;
  uint32_t quotaRecoveryEpoch = 0;
  uint32_t otaVisualSequence = 0;
  uint8_t otaVisualPercent = 0;
  bool otaVisualAnimate = false;
  uint8_t remainingPercent = 100;
  bool quotaKnown = false;
  bool quotaFresh = false;
  bool quotaAvailable = false;
  bool holidayTree = false;
  uint8_t activityPercent = 0;
  uint8_t brightness = PROJECT_BRIGHTNESS;
  uint8_t airAlertLevel = 0;
  bool airAlertStale = false;
  bool airAlertBlink = false;
  uint8_t lightFirst = 0;
  uint8_t lightSecond = 0;
  bool lightFollowMatrix = true;
  bool lightForcedOff = false;
  bool connected = false;
  bool accountLinked = false;
  bool on = true;
  bool blackHolePreview = false;
  uint32_t blackHolePreviewStartedAt = 0;
  bool memorialActive = false;
  bool memorialScheduled = false;
  uint32_t memorialStartedAt = 0;
  uint32_t memorialDurationMs = 60000;
  Maintenance maintenance = Maintenance::None;
  uint32_t maintenanceEpoch = 0;
  char ip[16] = "192.168.4.1";
  AgentInput agents[kAgentCapacity] = {};
};

struct RenderStatus {
  uint32_t otaVisualSequence = 0;
  uint32_t frames = 0;
  uint32_t missedDeadlines = 0;
  uint32_t lastFrameUs = 0;
  uint32_t maintenanceEpoch = 0;
  uint32_t sceneProgress = 0;
  uint32_t stackFreeBytes = 0;
  uint8_t outputLimitPercent = 100;
  uint32_t estimatedSupplyMa = 0;
  int32_t ledError = 0;
  uint8_t activeMeteors = 0;
  bool assetsReady = false;
  bool watchdogReady = false;
  bool quiescent = false;
  bool sceneVisible = false;
  bool memorialTransition = false;
  bool lightAllowed = false;
  uint8_t lightFirstOutput = 0;
  uint8_t lightSecondOutput = 0;
};

enum class CommandKind : uint8_t { Wifi, Power, Brightness, Schedule, Color, SkyColors, Restart, Update, AgentPoll, AgentUpgrade, AgentRename, AgentUninstall, MemorialSave, MemorialPlay, MemorialStop, AirAlertSave, AirAlertTest, AirAlertStop, ExternalLight, BuzzerTest, BuzzerVolume, BlackHolePlay, BlackHoleStop, QuotaRotation, AgentCheckAll };
struct NetworkCommand {
  uint64_t agentVersion = 0;
  uint64_t agentNonceCounter = 0;
  uint64_t agentFailedVersion = 0;
  uint64_t agentActionAck = 0;
  bool agentManagement = false;
  uint8_t agentActionResult = 0;
  char agentName[49] = {};
  CommandKind kind = CommandKind::Update;
  uint32_t clientId = 0;
  uint32_t rgb = 0;
  uint32_t codexSkyColor = 0;
  uint32_t claudeSkyColor = 0;
  uint16_t start = 0;
  uint16_t end = 0;
  uint8_t value = 0;
  uint8_t days = 0;
  bool enabled = false;
  bool automatic = false;
  char ssid[33] = {};
  char password[65] = {};
};

struct AssetStore {
  uint8_t *animation = nullptr;
  uint8_t *effects = nullptr;
  size_t animationSize = 0;
  size_t effectsSize = 0;
  uint8_t *claudeAnimation = nullptr;
  uint8_t *claudeEffects = nullptr;
};

extern QueueHandle_t controlQueue;
extern QueueHandle_t renderStatusQueue;
extern QueueHandle_t commandQueue;
extern AssetStore assets;

bool initializeRuntime();
bool loadAssets();
void renderTask(void *argument);
void networkTask(bool confirmationPending);

inline uint32_t uptimeMs() {
  return static_cast<uint32_t>(xTaskGetTickCount() * portTICK_PERIOD_MS);
}
