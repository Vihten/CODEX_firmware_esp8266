// Compiled by test_agent_update_bridge.py against the production artifact handler.
#include "agent_update.hpp"
#include <cassert>
#include <string>
#ifdef _WIN32
#include <winsock2.h>
#include <ws2tcpip.h>
#else
#include <netinet/in.h>
#include <sys/socket.h>
#endif
#define CONFIG_LWIP_IPV6 1

using esp_err_t = int;
struct HandlerScope {};
struct httpd_req_t { const char *uri; uint32_t peer; std::string file; };
namespace agent_release { constexpr uint64_t version = 20261201000000ULL; }
uint64_t now;
uint64_t maintenanceClockMs() { return now; }
uint32_t socketPeer;
enum class Family { IPv4, Mapped, IPv6, Short };
Family family = Family::IPv4;
int httpd_req_to_sockfd(httpd_req_t *req) { socketPeer = req->peer; return 1; }
int testGetPeer(int, sockaddr *address, socklen_t *size) {
  if (family == Family::IPv4) {
    sockaddr_in peer{};
    peer.sin_family = AF_INET;
    peer.sin_addr.s_addr = socketPeer;
    std::memcpy(address, &peer, sizeof(peer));
    *size = sizeof(peer);
  } else {
    sockaddr_in6 peer{};
    peer.sin6_family = AF_INET6;
    auto *ip = reinterpret_cast<uint8_t *>(&peer.sin6_addr);
    if (family == Family::IPv6) ip[0] = 0x20;
    else ip[10] = ip[11] = 0xff;
    std::memcpy(ip + 12, &socketPeer, 4);
    std::memcpy(address, &peer, sizeof(peer));
    *size = family == Family::Short ? 4 : sizeof(peer);
  }
  return 0;
}
#define getpeername testGetPeer
int serveWebFile(httpd_req_t *req, const char *path, const char *) { req->file = path; return 200; }
int error(httpd_req_t *, const char *status, const char *) { return std::stoi(status); }
agent_update::ArtifactLeases agentArtifactLeases;
#include "handlers.inc"

void checkFiles(uint32_t ip, const char *url, const char *directory) {
  for (const char *name : {"manifest.json", "package.zip"}) {
    const std::string path = std::string(url) + "/" + name;
    httpd_req_t req{path.c_str(), ip, {}};
    if (!directory) assert(agentUpdateArtifact(&req) == 409 && req.file.empty());
    else {
      assert(agentUpdateArtifact(&req) == 200);
      assert(req.file == std::string(directory) + "/" + name);
    }
  }
}

void checkSleepingAgent(uint32_t start) {
  constexpr uint64_t installed = agent_update::bridgeVersion - 1;
  constexpr uint64_t release = agent_release::version;
  const uint32_t deadline = start + agent_update::requestMs;
  const uint32_t retry = deadline + 15u * 60u * 1000u;
  agent_update::Table table;
  auto poll = [&](uint32_t client, uint32_t time, uint64_t counter, uint64_t failed = 0) {
    return table.poll(client, installed, time, counter, failed, false, 0, 0, release);
  };
  for (uint32_t client = 1; client <= 3; ++client)
    assert(poll(client, start, 1) == agent_update::bridgeVersion);
  // Client 1 sleeps through the entire cooldown and returns before housekeeping runs.
  auto sleeping = table;
  assert(!sleeping.poll(1, installed, retry, 1, 0, false, 0, 0, release));
  assert(sleeping.poll(1, installed, retry, 2, 0, false, 0, 0, release) == agent_update::bridgeVersion);
  assert(sleeping.find(1)->requestedAt == retry && sleeping.find(1)->version == installed);
  // Late housekeeping must still measure the cooldown from the original deadline.
  table.expire(retry - 1);
  assert(poll(2, retry - 1, 2) == 0);
  assert(poll(2, retry, 3) == agent_update::bridgeVersion);
  assert(poll(3, retry, 2, agent_update::bridgeVersion) == 0);
  assert(poll(3, retry + 1, 3) == 0 && !table.request(3, release, retry + 1));
}

void checkGithubRequests(uint64_t version, uint64_t release) {
  using namespace agent_update;
  Table table;
  auto poll = [&](uint64_t nonce, uint32_t time) {
    return table.poll(1, version, time, nonce, version + 100, true, 0, 0, release);
  };
  assert(!poll(10, 100) && !table.target(1, 100));
  assert(table.request(1, release, 101) && table.request(1, release, 102));
  assert(table.find(1)->requestedAt == 101 && table.target(1, 102) == checkNow);
  assert(!table.requestAction(1, Action::Rename, 5, "PC", 102));
  assert(!poll(10, 103) && table.target(1, 103) == checkNow);
  assert(poll(11, 104) == checkNow && !table.target(1, 104));
  assert(!poll(11, 105) && !poll(12, 106) && table.find(1)->version == version);
  assert(table.request(1, release, 107));
  assert(!poll(13, 107 + requestMs) && table.find(1)->updateExpired);
  assert(table.request(1, release, 108 + requestMs));
  assert(poll(14, 109 + requestMs) == checkNow && !table.find(1)->updateExpired);
  assert(!table.request(1, release, 109 + requestMs + freshMs));
  httpd_req_t req{"/agent-update-poll", 0, {}};
  assert(downloadTarget(&req, version, checkNow, release, grantAgentArtifact) == checkNow);
}

int main() {
  checkGithubRequests(agent_update::githubCheckVersion, 0);
  checkGithubRequests(agent_update::githubCheckVersion + 1, agent_update::githubCheckVersion + 2);
  checkSleepingAgent(100);
  checkSleepingAgent(UINT32_MAX - agent_update::requestMs / 2);
  checkSleepingAgent(UINT32_MAX - agent_update::requestMs - 100);
  constexpr uint64_t bridge = agent_update::bridgeVersion, chat = 20261127120000ULL, old = bridge - 1;
  constexpr uint32_t ip = 0x0200000a, other = 0x0300000a;
  agent_update::Table table;
  now = 1;
  uint64_t counter = 0;
  auto offer = [&](uint32_t id, uint64_t installed, uint32_t peer) {
    httpd_req_t poll{"/agent-update-poll", peer, {}};
    const uint64_t next = table.poll(id, installed, now, ++counter, 0, true, 0, 0, agent_release::version);
    return agent_update::downloadTarget(&poll, installed, next, agent_release::version, grantAgentArtifact);
  };
  checkFiles(ip, "/agent-update", nullptr);
  assert(offer(1, old, ip) == bridge);
  assert(table.find(1)->version == old);
  family = Family::Mapped;
  assert(!offer(2, chat, ip) && !offer(2, chat, 0));
  checkFiles(ip, "/agent-update", "agent-update-bridge");
  family = Family::IPv6;
  checkFiles(ip, "/agent-update", nullptr);
  family = Family::Short;
  checkFiles(ip, "/agent-update", nullptr);
  family = Family::IPv4;
  assert(offer(2, chat, other) == agent_release::version);
  checkFiles(other, "/agent-update", "agent-update");
  assert(offer(1, bridge, ip) == agent_release::version);
  table.poll(1, bridge, 2);
  assert(!offer(1, old, ip));
  checkFiles(ip, "/agent-update-final", "agent-update");
  checkFiles(ip, "/agent-update", "agent-update-bridge");
  now += agent_update::ArtifactLeases::durationMs;
  checkFiles(ip, "/agent-update", nullptr);
  assert(offer(2, chat, ip) == agent_release::version);
  checkFiles(ip, "/agent-update", "agent-update");
  table.poll(1, agent_release::version, now);
  assert(!table.target(1, now) && !offer(1, agent_release::version, ip));
  now = agent_update::requestMs + 1;
  assert(!offer(2, chat, ip));
  table.expire(now);
  assert(!offer(2, chat, ip) && table.find(2)->updateExpired);
  assert(table.request(2, agent_release::version, now));
  assert(offer(2, chat, ip) == agent_release::version);
  table.poll(3, old, now);
  assert(table.request(3, chat, now));
  assert(table.pollTarget(3, old, 0, now) == bridge && !table.pollTarget(3, old, chat, now));
  table.poll(3, old, now, 1, chat);
  assert(!table.target(3, now) && !table.request(3, chat, now));
  assert(!offer(3, old, other));
  table.poll(4, chat, now, 0, 0, true);
  assert(table.requestAction(4, agent_update::Action::Rename, 1, "PC", now));
  assert(!offer(4, chat, other));
  assert(!table.poll(4, chat, now, ++counter, 0, true, 1, 1, agent_release::version));
  assert(offer(4, chat, other) == agent_release::version);
}
