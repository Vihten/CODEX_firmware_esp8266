#include "../main/telegram_alert.hpp"
#include "../main/air_alert_visual.hpp"
#include <cassert>
#include <string>
using namespace air_alert;

static std::string post(unsigned id, const char *body) {
  return "<div class='tgme_widget_message' data-post='vmroficial/" + std::to_string(id) +
    "'><div class='tgme_widget_message_text'>" + body +
    "</div><time datetime='2026-12-23T09:20:00Z'></time></div>";
}
static bool parse(const std::string &posts, telegram::Page &p) {
  const auto html = "<html><body><section class='tgme_channel_history js-message_history'>" +
    posts + "</section></body></html>";
  return telegram::parsePage(html.data(), html.size(), p);
}
int main() {
  telegram::Page page;
  const auto yellow = post(100, "🟡ПОВІТРЯНА ТРИВОГА🟡<br>Жовтий рівень<br>Дронова загроза");
  const auto red = post(101, "🔴❗️ЗМІНА РІВНЯ ПОВІТРЯНОЇ ТРИВОГИ❗️🔴<br><b>Червоний рівень</b><br>Ракетна загроза");
  assert(parse(yellow,page) && page.level==Level::Yellow);
  assert(parse(yellow+red,page) && page.eventId==101 && page.level==Level::Red);
  assert(page.canApply(0,Level::Unknown));
  assert(parse(red,page) && !page.canApply(99,Level::Clear) && page.canApply(100,Level::Yellow));
  assert(parse(post(100,"Відбій повітряної тривоги")+red,page) && !page.canApply(99,Level::Red));
  assert(!parse(post(101,"Рівень тривоги підвищено до червоного<br>Рівень тривоги знижено до жовтого"),page));
  const auto back = post(102, "Рівень тривоги знижено до жовтого");
  assert(parse(yellow+red+back,page) && page.eventId==102 && page.level==Level::Yellow);
  assert(parse(post(103,"Під час навчань обговорили зміну рівня тривоги<br>Червоний рівень"),page) && !page.eventId);
  assert(parse(post(104,"🔴"),page) && !page.eventId);
  assert(parse(post(105,"<div class='tgme_widget_message_reply'>Зміна рівня тривоги<br>Червоний рівень</div>Новини"),page) && !page.eventId);
  assert(!parse(post(106,"Зміна рівня тривоги<br>Жовтий рівень<br>Ракетна загроза"),page));
  assert(parse(red+post(107,"ВІДБІЙ ПОВІТРЯНОЇ ТРИВОГИ"),page) && page.level==Level::Clear);
  State state;
  PollResult r{};
  r.valid=true; r.headId=r.messageId=120; r.messageTime=1798017600;
  r.level=Level::Yellow;
  assert(state.accept(r,0,100));
  Visual visual;
  visual.update(uint8_t(state.effective(100,true,true,true)),100);
  assert(visual.glyphLevel()==1);
  r.level=Level::Red;
  assert(state.accept(r,0,200) && state.last==Level::Red);
  visual.update(uint8_t(state.effective(200,true,true,true)),200);
  assert(visual.glyphLevel()==2);
  const auto frame=visual.update(2,200+kTransitionMs);
  assert(frame.red>frame.green && frame.amount==1);
  r.level=Level::Clear;
  assert(!state.accept(r,0,300) && state.last==Level::Red);
  r.level=Level::Yellow;
  r.messageId=119;
  assert(!state.accept(r,0,400));
  r.messageId=120;
  ++r.messageTime;
  assert(!state.accept(r,0,500));
  --r.messageTime;
  assert(!state.accept(r,0,600) && state.last==Level::Red && state.confirmingDowngrade);
  r.level=Level::Red;
  assert(state.accept(r,0,700) && !state.confirmingDowngrade);
  r.level=Level::Yellow;
  assert(!state.accept(r,0,800) && state.last==Level::Red);
  assert(state.accept(r,0,900) && state.last==Level::Yellow);
  visual.update(uint8_t(state.effective(900,true,true,true)),900);
  assert(visual.glyphLevel()==1);
  r.headId=r.messageId=121; r.level=Level::Clear;
  assert(state.accept(r,0,700) && state.last==Level::Clear);
  r.level=Level::Red;
  assert(!state.accept(r,0,800));
}
