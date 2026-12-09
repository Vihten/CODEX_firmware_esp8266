#pragma once
#include <cstddef>
#include <cstdint>
#include <cstring>

namespace agent_update {
constexpr uint32_t freshMs = 60000, requestMs = 600000;
constexpr uint32_t retryBackoffMs = 15 * 60 * 1000;
constexpr uint64_t bridgeVersion = 20261126000000ULL;
constexpr uint64_t githubCheckVersion = 20261201130000ULL;
constexpr uint64_t checkNow = 1;
inline uint64_t agentUpdateTarget(uint64_t installed, uint64_t release) {
  if (installed >= release) return 0;
  return installed < bridgeVersion && release > bridgeVersion ? bridgeVersion : release;
}
enum class Artifact : uint8_t { None, Bridge, Final };
template<class Request>
uint64_t downloadTarget(Request *request, uint64_t installed, uint64_t target, uint64_t release,
                        bool (*grant)(Request *, uint64_t)) {
  // Only the bridge updater has distinct final URLs. Other shipped clients
  // need a matching lease before the poll can authorize their download.
  if (!target || (installed >= githubCheckVersion && target == checkNow) || installed == bridgeVersion || release <= bridgeVersion) return target;
  return grant && grant(request, target) ? target : 0;
}
// Accessed only by the single HTTP server task. Keep both GETs on one stage
// across separate sockets, including when several PCs share a NAT address.
struct ArtifactLeases {
  static constexpr uint64_t durationMs = 45000;
  struct Lease { uint32_t ip = 0; Artifact artifact = Artifact::None; uint64_t until = 0; };
  Lease slots[12]{};
  Artifact lookup(uint32_t ip, uint64_t now) const {
    for (const auto &slot : slots)
      if (ip && slot.ip == ip && now < slot.until) return slot.artifact;
    return Artifact::None;
  }
  bool grant(uint32_t ip, Artifact artifact, uint64_t now) {
    if (!ip || artifact == Artifact::None) return false;
    Lease *free = nullptr;
    for (auto &slot : slots) {
      if (now >= slot.until) { free = &slot; continue; }
      if (slot.ip != ip) continue;
      if (slot.artifact != artifact) return false;
      slot.until = now + durationMs;
      return true;
    }
    if (!free) return false;
    *free = {ip, artifact, now + durationMs};
    return true;
  }
};
enum class Action : uint8_t { None, Rename, Uninstall };
struct Entry {
  uint64_t version = 0, requested = 0, lastCounter = 0, failed = 0;
  uint32_t clientId = 0, polledAt = 0, requestedAt = 0;
  uint64_t actionId = 0, checkCounter = 0;
  uint32_t actionAt = 0;
  Action action = Action::None;
  uint8_t actionState = 0;
  bool management = false;
  bool updateExpired = false;
  char actionName[49] = {};
  bool githubChecks() const { return version >= githubCheckVersion; }
  bool canRequest(uint64_t release) const {
    return githubChecks() || agentUpdateTarget(version, release) > failed;
  }
  void expireRequest(uint32_t now) {
    const uint32_t elapsed = now - requestedAt;
    if (requested && elapsed >= requestMs) {
      requested = 0;
      updateExpired = true;
    }
    if (updateExpired && elapsed >= requestMs + retryBackoffMs) updateExpired = false;
  }
};
struct Table {
  Entry entries[12] = {};
  const Entry *find(uint32_t id) const {
    for (const auto &entry : entries) if (id && entry.clientId == id) return &entry;
    return nullptr;
  }
  uint64_t poll(uint32_t id, uint64_t version, uint32_t now, uint64_t counter = 0, uint64_t failed = 0,
      bool management = false, uint64_t ack = 0, uint8_t result = 0, uint64_t release = 0) {
    if (!id) return 0;
    Entry *slot = nullptr;
    for (auto &entry : entries) if (entry.clientId == id) { slot = &entry; break; }
    if (!slot) for (auto &entry : entries) if (!entry.clientId) { slot = &entry; break; }
    if (!slot || (slot->clientId && version < slot->version)) return 0;
    const bool confirming = ack && ack == slot->actionId && slot->actionState == 1 && result && now - slot->actionAt < requestMs;
    if (counter && (counter < slot->lastCounter || (counter == slot->lastCounter && !confirming))) return 0;
    if (counter) slot->lastCounter = counter;
    if (version >= githubCheckVersion && !slot->githubChecks()) {
      // A PC can leave the bootstrap path by updating independently.
      slot->requested = 0;
      slot->updateExpired = false;
    }
    slot->expireRequest(now);
    slot->clientId = id; slot->version = version; slot->polledAt = now;
    slot->management = management;
    if (ack && ack == slot->actionId && slot->actionState == 1 && result && now - slot->actionAt < requestMs)
      slot->actionState = result == 1 ? 2 : 3;
    if (failed > slot->failed) slot->failed = failed;
    if (version >= slot->failed) slot->failed = 0;
    if (slot->githubChecks()) {
      if (slot->requested && counter && !ack && slot->actionState != 1) {
        slot->requested = 0;
        slot->checkCounter = counter;
        return checkNow;
      }
      return 0;
    }
    if (slot->requested && slot->failed >= agentUpdateTarget(version, slot->requested)) slot->requested = 0;
    if (version >= slot->requested) slot->requested = 0;
    if (ack || slot->actionState == 1) return 0;
    if (release && !slot->requested && !slot->updateExpired) request(id, release, now);
    return pollTarget(id, version, failed, now);
  }
  uint64_t target(uint32_t id, uint32_t now) const {
    const auto *entry = find(id);
    if (!entry || now - entry->requestedAt >= requestMs) return 0;
    return entry->requested;
  }
  uint64_t pollTarget(uint32_t id, uint64_t version, uint64_t failed, uint32_t now) const {
    const auto *entry = find(id);
    if (!entry || version < entry->version) return 0;
    const uint64_t next = agentUpdateTarget(version, target(id, now));
    return next > failed && next > entry->failed ? next : 0;
  }
  bool canCheckNow(uint32_t id, uint32_t now) const {
    const auto *entry = find(id);
    return entry && entry->githubChecks() && now - entry->polledAt < freshMs &&
        entry->actionState != 1 && !target(id, now);
  }
  bool request(uint32_t id, uint64_t release, uint32_t now) {
    for (auto &entry : entries) if (id && entry.clientId == id &&
        now - entry.polledAt < freshMs && entry.canRequest(release) && entry.actionState != 1) {
      if (!target(id, now)) {
        entry.requested = entry.githubChecks() ? checkNow : release;
        entry.requestedAt = now;
        entry.updateExpired = false;
        entry.checkCounter = 0;
      }
      return true;
    }
    return false;
  }
  const Entry *pendingAction(uint32_t id, uint32_t now) const {
    const auto *entry = find(id);
    return entry && entry->actionState == 1 && now - entry->actionAt < requestMs ? entry : nullptr;
  }
  bool requestAction(uint32_t id, Action action, uint64_t actionId, const char *name, uint32_t now) {
    if (!actionId || action == Action::None || !name || std::strlen(name) > 48) return false;
    for (auto &entry : entries) if (id && entry.clientId == id && entry.management &&
        now - entry.polledAt < freshMs && entry.actionState != 1 && !target(id, now)) {
      entry.action = action; entry.actionId = actionId; entry.actionAt = now; entry.actionState = 1;
      std::strncpy(entry.actionName, name, sizeof(entry.actionName) - 1);
      entry.actionName[sizeof(entry.actionName) - 1] = 0;
      return true;
    }
    return false;
  }
  void expire(uint32_t now) {
    for (auto &entry : entries) {
      entry.expireRequest(now);
      if (entry.actionState == 1 && now - entry.actionAt >= requestMs) entry.actionState = 4;
    }
  }
};
} // namespace agent_update
