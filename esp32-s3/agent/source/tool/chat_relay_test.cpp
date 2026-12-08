#include "chat_relay.hpp"
#include <algorithm>
#include <atomic>
#include <cassert>
#include <cstdio>
#include <cstdlib>
#include <map>
#include <new>
#include <string>
#include <vector>
#ifdef _WIN32
#define NOMINMAX
#include <windows.h>
#include <bcrypt.h>
#else
#include <openssl/hmac.h>
#endif

using esp_err_t = int;
using nvs_handle_t = int;
using httpd_method_t = int;
constexpr int ESP_OK=0, ESP_FAIL=-1, ESP_ERR_NVS_NOT_FOUND=1, NVS_READONLY=0, NVS_READWRITE=1;
constexpr int MALLOC_CAP_SPIRAM=1, MALLOC_CAP_8BIT=2, pdTRUE=1, HTTP_POST=1, HTTP_GET=2;
constexpr auto pdMS_TO_TICKS = [](int n){ return n; };
using portMUX_TYPE = int;
constexpr int portMUX_INITIALIZER_UNLOCKED = 0;
void portENTER_CRITICAL(int *lock) { assert(!*lock); ++*lock; }
void portEXIT_CRITICAL(int *lock) { assert(*lock); --*lock; }
using StaticSemaphore_t = int;
using SemaphoreHandle_t = int*;
int viewLock;
auto viewMutex = &viewLock;
auto xSemaphoreCreateMutexStatic(int *p) { return p; }
int xSemaphoreTake(int *p,int) { assert(!*p); *p=1; return 1; }
void xSemaphoreGive(int *p) { assert(*p); *p=0; }
void vSemaphoreDelete(int*) {}
void *heap_caps_malloc(size_t size,int) { return std::malloc(size); }
void heap_caps_free(void *p) { std::free(p); }
constexpr uint32_t kAgentTimeout = 7000;
struct AgentInput { uint32_t clientId{}, seenAt{}; bool present{}; char name[49]{}; };
enum class Maintenance { None, Persist };
struct ControlFrame { AgentInput agents[12]; Maintenance maintenance{}; };
struct { bool nvsReady=true; } model;
struct { bool restarting=false; ControlFrame control{}; } sharedView;
char agentUpdateBoot[]="0123456789abcdef";
char agentUpdateKey[33]="0123456789abcdef0123456789abcdef";
uint64_t nowMs=1;
auto maintenanceClockMs() { return nowMs; }
auto uptimeMs() { return uint32_t(nowMs); }
struct HandlerScope {};
template<size_t N> void copy(char (&out)[N],const char *s) { std::snprintf(out,N,"%s",s); }
std::map<std::string,std::vector<uint8_t>> committed, staged;
bool failCommit=false;
unsigned writes=0;
int nvs_open(const char*,int,int *h) { *h=1; staged=committed; return 0; }
void nvs_close(int) {}
int nvs_get_blob(int,const char *k,void *out,size_t *n) {
  if (!committed.count(k)) return ESP_ERR_NVS_NOT_FOUND;
  auto &v=committed[k]; if (*n<v.size()) return -1;
  std::memcpy(out,v.data(),v.size()); *n=v.size(); return 0;
}
int nvs_set_blob(int,const char *k,const void *data,size_t n) {
  auto *p=static_cast<const uint8_t*>(data); staged[k]={p,p+n}; ++writes; return 0;
}
int nvs_commit(int) { if (failCommit) return -1; committed=staged; return 0; }
struct httpd_req_t {
  const char *uri;
  std::string body, reply;
  std::map<std::string,std::string> headers, response;
  size_t content_len=0, offset=0;
  int status=200;
};
int httpd_req_recv(httpd_req_t *r,char *out,size_t n) {
  n=std::min(n,r->body.size()-r->offset); std::memcpy(out,r->body.data()+r->offset,n); r->offset+=n; return int(n);
}
size_t httpd_req_get_hdr_value_len(httpd_req_t *r,const char *name) { return r->headers[name].size(); }
int httpd_req_get_hdr_value_str(httpd_req_t *r,const char *name,char *out,size_t n) {
  const auto &v=r->headers[name]; if (v.empty() || v.size()>=n) return -1; std::strcpy(out,v.c_str()); return 0;
}
template<size_t N> bool header(httpd_req_t *r,const char *k,char (&out)[N]) {
  return !httpd_req_get_hdr_value_str(r,k,out,N);
}
int httpd_req_get_url_query_str(httpd_req_t *r,char *out,size_t n) {
  auto *q=std::strchr(r->uri,'?'); if (!q || std::strlen(++q)>=n) return -1;
  std::strcpy(out,q); return 0;
}
void httpd_resp_set_hdr(httpd_req_t *r,const char *k,const char *v) { r->response[k]=v; }
void httpd_resp_set_type(httpd_req_t*,const char*) {}
void httpd_resp_set_status(httpd_req_t *r,const char *s) { r->status=std::atoi(s); }
int httpd_resp_sendstr(httpd_req_t *r,const char *s) { r->reply=s; return 0; }
int error(httpd_req_t *r,const char *s,const char*) { httpd_resp_set_status(r,s); return 0; }
bool agentMac(const uint8_t *key,size_t n,const char *text,uint8_t (&out)[32]) {
#ifdef _WIN32
  BCRYPT_ALG_HANDLE alg{};
  assert(BCryptOpenAlgorithmProvider(&alg,BCRYPT_SHA256_ALGORITHM,nullptr,BCRYPT_ALG_HANDLE_HMAC_FLAG)==0);
  auto result=BCryptHash(alg,const_cast<uint8_t*>(key),ULONG(n),reinterpret_cast<PUCHAR>(const_cast<char*>(text)),
      ULONG(std::strlen(text)),out,32);
  BCryptCloseAlgorithmProvider(alg,0); return result==0;
#else
  unsigned len=0; return HMAC(EVP_sha256(),key,int(n),reinterpret_cast<const uint8_t*>(text),std::strlen(text),out,&len) && len==32;
#endif
}
bool chatMachinePath(const char*);
#include "helpers.inc"
#include "network/chat.inc"

std::string sign(const std::string &data, unsigned byte) {
  uint8_t key[32],mac[32]; char hex[65]; std::memset(key,byte,32);
  assert(agentMac(key,32,data.c_str(),mac)); hexBytes(mac,hex); return hex;
}
httpd_req_t call(const char *path,const std::string &body="",const char *client="00000001",
    unsigned seq=1,const char *id="",const char *to="",unsigned keyByte=0x11,bool replayOldBoot=false) {
  httpd_req_t r{path,body};
  r.content_len=body.size();
  std::string prefix=std::string(replayOldBoot ? "0123456789abcdef" : agentUpdateBoot)+"\n"+client+"\n"+std::to_string(seq)+"\n";
  r.headers={{"X-Chat-Client",client},{"X-Chat-Seq",std::to_string(seq)},{"X-Chat-Id",id},{"X-Chat-To",to},
      {"X-Chat-Mac",sign("LFCHAT1\n"+prefix+path+"\n"+id+"\n"+to+"\n"+body,keyByte)}};
  chatPost(&r);
  if (r.status==200 && std::strcmp(path,"/chat/state") && std::strcmp(path,"/chat/enroll"))
    assert(r.response["X-Chat-Reply"]==sign("LFCHAT1-REPLY\n"+prefix+r.reply,keyByte));
  return r;
}
void resetService() {
  auto *s=chatState.exchange(nullptr);
  if(s) { s->~ChatService(); heap_caps_free(s); }
}
int main() {
  assert(!machineRoute("/chat/enroll",HTTP_POST) && !machineRoute("/chat/pair",HTTP_GET));
  assert(machineRoute("/chat/send",HTTP_POST) && !machineRoute("/chat/send",HTTP_GET));
  httpd_req_t page{"/chat/pair?client=DEADBEEF"};
  chatPairPage(&page); assert(page.status==200 && page.reply.find("value='DEADBEEF'")!=std::string::npos);
  assert(page.response["Referrer-Policy"]=="same-origin");
  page.uri="/chat/pair?client=DEADBEEF&key=bad"; chatPairPage(&page); assert(page.status==400);
  page.headers={{"Host","controller"},{"Origin","http://controller"}};
  assert(sameOrigin(&page)); page.headers["Origin"]="http://other"; assert(!sameOrigin(&page));
  loadChat();
  for (int i=0;i<2;++i) {
    auto &a=sharedView.control.agents[i]; a.clientId=i+1; a.present=true; copy(a.name,i?"Peer":"Sender");
  }
  std::string bind="client=00000001&key="+std::string(64,'1');
  nowMs=kAgentTimeout;
  assert(call("/chat/enroll",bind).status==409);
  for (auto &agent : sharedView.control.agents) agent.seenAt=uptimeMs();
  assert(call("/chat/enroll","client=00000003&key="+std::string(64,'3')).status==409);
  assert(call("/chat/enroll",bind).status==202);
  assert(call("/chat/roster").status==403);
  failCommit=true; assert(!persistChat() && chatSavePending());
  assert(call("/chat/enroll",bind).status==202 && call("/chat/roster").status==403);
  failCommit=false; assert(persistChat() && !chatSavePending());
  assert(call("/chat/enroll",bind).status==200);
  assert(call("/chat/enroll","client=00000001&key="+std::string(64,'2')).status==409);
  assert(call("/chat/enroll","client=00000002&key="+std::string(64,'2')).status==202 && persistChat());
  unsigned cleanWrites=writes;
  assert(call("/chat/state").reply=="{\"boot\":\"0123456789abcdef\"}");
  assert(call("/chat/roster","","00000002",1).status==403);
  auto roster=call("/chat/roster");
  assert(roster.reply.find("\"board\"")!=std::string::npos && roster.reply.find("\"name\":\"Sender\"")!=std::string::npos);
  assert(roster.reply.find("\"board_scroll_speed\":true") != std::string::npos);
  assert(call("/chat/roster").status==409);
  const char *uuid="00000000-0000-4000-8000-000000000001";
  std::string body="Hello\nПривіт \"!☃\ufe0f😂🙂👍✅👋❤\ufe0f🎉";
  auto send=[&](unsigned seq,const char *to,const std::string &text){ return call("/chat/send",text,"00000001",seq,uuid,to).status; };
  assert(send(2,"00000001",body)==400 && send(3,"00000003",body)==409);
  assert(send(4,"board,board",body)==400 && send(5,"board",std::string(513,'x'))==413);
  assert(send(6,"board",std::string("x\0y",3))==400 && send(7,"board","\xc0\x80")==400);
  assert(send(8,"board,00000002",body)==200);
  assert(send(9,"board,00000002","changed")==409);
  assert(call("/chat/ack","","00000001",10,uuid).status==200);
  auto inbox=call("/chat/inbox","","00000002",1,"","",0x22);
  assert(inbox.reply.find("Hello\\nПривіт \\\"!☃\ufe0f😂🙂👍✅👋❤\ufe0f🎉")!=std::string::npos);
  ChatBoardMessage boardMessage{};
  assert(takeBoardMessage(boardMessage) && body==boardMessage.text && boardMessage.scrollPercent==100 && !takeBoardMessage(boardMessage));
  assert(call("/chat/ack","","00000002",2,uuid,"",0x22).status==200);
  assert(call("/chat/ack","","00000002",3,uuid,"",0x22).status==200);
  nowMs+=kAgentTimeout; // Snapshot still has present=true until the network loop expires it.
  auto staleRoster=call("/chat/roster","","00000002",4,"","",0x22);
  assert(staleRoster.reply.find("\"name\":\"Sender\",\"online\":false")!=std::string::npos);
  assert(send(11,"00000002,board",body)==200 && !takeBoardMessage(boardMessage));
  assert(call("/chat/inbox","","00000002",5,"","",0x22).reply=="{\"messages\":[]}");
  auto receipts = [&](unsigned seq) { return call("/chat/roster","","00000001",seq).reply; };
  const std::string empty = "\"displayed_ids\":[]";
  const std::string visible = std::string("\"displayed_ids\":[\"") + uuid + "\"]";
  assert(receipts(12).find(empty) != std::string::npos);
  recordBoardDisplay(boardMessage);
  assert(receipts(13).find(visible) != std::string::npos);
  assert(call("/chat/roster","","00000002",6,"","",0x22).reply.find(empty) != std::string::npos);
  nowMs += displayReceiptMs - 1;
  assert(receipts(14).find(visible) != std::string::npos);
  ++nowMs;
  assert(receipts(15).find(empty) != std::string::npos);
  assert(send(16,"00000002,board",body)==200 && !takeBoardMessage(boardMessage));
  assert(receipts(17).find(empty) != std::string::npos);
  for (unsigned i = 0; i <= displayHistorySize; ++i) {
    std::snprintf(boardMessage.id, sizeof(boardMessage.id), "10000000-0000-4000-8000-%012u", i);
    recordBoardDisplay(boardMessage);
  }
  const auto bounded = receipts(18);
  assert(bounded.find("10000000-0000-4000-8000-000000000000") == std::string::npos);
  for (unsigned i = 1; i <= displayHistorySize; ++i) {
    char id[37];
    std::snprintf(id, sizeof(id), "10000000-0000-4000-8000-%012u", i);
    assert(bounded.find(id) != std::string::npos);
  }
  const char *speedId="10000000-0000-4000-8000-000000000010";
  unsigned speedSeq = 19;
  auto speedSend = [&](const char *to) {
    return call("/chat/send",body,"00000001",speedSeq++,speedId,to).status;
  };
  for (const char *invalid : {"board@49","board@401","board@050","board@","board@+50","board@50,00000002"})
    assert(speedSend(invalid)==400);
  assert(speedSend("board@400")==200);
  assert(call("/chat/send",body,"00000001",speedSeq-1,speedId,"board@400").status==409);
  assert(takeBoardMessage(boardMessage) && boardMessage.scrollPercent==400 && body==boardMessage.text);
  assert(speedSend("board@400")==200 && !takeBoardMessage(boardMessage));
  assert(speedSend("board@399")==409 && speedSend("board")==409 && !takeBoardMessage(boardMessage));
  assert(persistChat() && writes==cleanWrites);
  resetService(); agentUpdateBoot[0]='f'; loadChat();
  assert(call("/chat/roster","","00000001",1,"","",0x11,true).status==403);
  assert(call("/chat/roster").status==200 && !takeBoardMessage(boardMessage));
  assert(send(2,"board,00000002",body)==409 && !takeBoardMessage(boardMessage));
  for(unsigned i=0;i<9;++i) {
    char id[37]; std::snprintf(id,sizeof(id),"10000000-0000-4000-8000-%012u",i);
    if (i==6) {
      assert(call("/chat/send","x","00000001",20,id,"board").status==429);
      nowMs+=60000;
    }
    assert(call("/chat/send","x","00000001",11+i+(i>=6?10:0),id,"board").status==(i==8?429:200));
  }
  assert(takeBoardMessage(boardMessage) && boardMessage.id[35]=='0');
  nowMs+=chat::retentionMs;
  assert(!takeBoardMessage(boardMessage));
  for(unsigned i=1;i<=60;++i) assert(call("/chat/inbox","","00000002",i,"","",0x22).status==200);
  assert(call("/chat/inbox","","00000002",61,"","",0x22).status==429);
  resetService();

  // Automatic pairing from the shared update secret. Fixed vector shared with
  // tools/codex-lan-agent/test_chat_diagnostics.ps1 (Get-ChatDerivedKey).
  assert(machineRoute("/chat/auto-enroll",HTTP_POST) && !machineRoute("/chat/auto-enroll",HTTP_GET));
  committed.clear(); std::strcpy(agentUpdateBoot,"0123456789abcdef"); loadChat();
  for (auto &agent : sharedView.control.agents) agent.seenAt=uptimeMs();
  const std::string vectorMac="9e4494f3817515ab3b809225119e43472f9968e376347cd4f62ddee525f14796";
  uint8_t derived[32]; assert(chatDerivedKey(1,derived));
  char derivedHex[65]; hexBytes(derived,derivedHex);
  assert(std::string(derivedHex)=="65fd4a1fc3435213f5d9e981e56e262add2db1b4c4d24bcad14cbd14b589a231");
  auto autoEnroll=[](const std::string &body){
    httpd_req_t r{"/chat/auto-enroll",body}; r.content_len=body.size(); chatPost(&r); return r;
  };
  assert(autoEnroll("client=00000001&mac="+std::string(64,'0')).status==403);
  assert(autoEnroll("client=00000001").status==400 && autoEnroll("client=0000000g&mac="+vectorMac).status==400);
  auto first=autoEnroll("client=00000001&mac="+vectorMac);
  assert(first.status==202 && first.reply=="{\"state\":\"pending\"}" && first.response["X-Chat-Reply"].size()==64);
  assert(autoEnroll("client=00000001&mac="+vectorMac).status==202 && chatSavePending());
  assert(persistChat() && !chatSavePending());
  auto done=autoEnroll("client=00000001&mac="+vectorMac);
  assert(done.status==200 && done.reply=="{\"state\":\"enrolled\"}");
  assert(done.response["X-Chat-Reply"]=="81656a9da7dd7d546e9cc2b3da2fc60903480d6c030271a3aa8a11a9ce87d60f");
  // The derived key now authenticates ordinary chat requests.
  {
    httpd_req_t r{"/chat/roster",""};
    const std::string text="LFCHAT1\n0123456789abcdef\n00000001\n1\n/chat/roster\n\n\n";
    uint8_t mac[32]; char hex[65]; assert(agentMac(derived,32,text.c_str(),mac)); hexBytes(mac,hex);
    r.headers={{"X-Chat-Client","00000001"},{"X-Chat-Seq","1"},{"X-Chat-Id",""},{"X-Chat-To",""},{"X-Chat-Mac",hex}};
    chatPost(&r); assert(r.status==200 && r.reply.find("\"self_id\":\"00000001\"")!=std::string::npos);
  }
  // A manually paired PC keeps its key: automatic pairing cannot replace it.
  assert(call("/chat/enroll","client=00000002&key="+std::string(64,'2')).status==202 && persistChat());
  {
    uint8_t other[32]; assert(chatDerivedKey(2,other));
    char text[64]; std::snprintf(text,sizeof(text),"LFCHAT1-AUTO\n0123456789abcdef\n00000002");
    uint8_t mac[32]; char hex[65]; assert(agentMac(other,32,text,mac)); hexBytes(mac,hex);
    assert(autoEnroll(std::string("client=00000002&mac=")+hex).status==409);
  }
  // A proof from an earlier boot is rejected; offline agents cannot pair.
  agentUpdateBoot[0]='f';
  assert(autoEnroll("client=00000001&mac="+vectorMac).status==403);
  nowMs+=kAgentTimeout;
  assert(autoEnroll("client=00000001&mac="+vectorMac).status==409);
  agentUpdateKey[0]=0;
  for (auto &agent : sharedView.control.agents) agent.seenAt=uptimeMs();
  assert(autoEnroll("client=00000001&mac="+vectorMac).status==503);
  resetService();
}
