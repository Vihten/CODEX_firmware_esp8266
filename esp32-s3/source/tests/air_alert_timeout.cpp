#include "../main/telegram_alert.hpp"
#include <cassert>
#include <string>

using air_alert::detail::municipalReadDeadline;
static_assert(air_alert::kPollBudgetMs == 8000);
static_assert(air_alert::detail::kMunicipalConnectUs == 4500000);
constexpr int64_t pollEnd = air_alert::detail::kMunicipalPollBudgetMs * 1000;
constexpr int64_t pageEnd = 6500000;

// Each call represents another 4 KiB of parsed municipal response body.
static_assert(municipalReadDeadline(5000000, pageEnd, pollEnd, 1000000) == 5000000);
static_assert(municipalReadDeadline(5000000, pageEnd, pollEnd, 5000000) == 5000000);
static_assert(municipalReadDeadline(5000000, pageEnd, pollEnd, 5000001) == 5000000);
constexpr auto extended = municipalReadDeadline(6400000, pageEnd, pollEnd, 6300000);
static_assert(extended == 7050000);
constexpr auto progressing = municipalReadDeadline(extended, pageEnd, pollEnd, 7000000);
static_assert(progressing == 7750000);
constexpr auto continued = municipalReadDeadline(progressing, pageEnd, pollEnd, 7502000);
static_assert(continued == 8252000);
constexpr auto last = municipalReadDeadline(continued, pageEnd, pollEnd, 8250000);
static_assert(last == 9000000 && last + air_alert::detail::kParseBudgetUs == pollEnd);
static_assert(municipalReadDeadline(last, pageEnd, pollEnd, last - 1) == last);
// A later page already bounded by the poll retains its existing allowance.
static_assert(municipalReadDeadline(9400000, pollEnd, pollEnd, 9300000) == 9900000);
static_assert(municipalReadDeadline(pollEnd, pollEnd, pollEnd, pollEnd - 1) == pollEnd);

int main() {
  namespace tg = air_alert::telegram;
  tg::detail::ParseBudget budget;
  budget.beforeDeadline = [](int64_t) { return true; };
  tg::detail::Classes classes;
  const std::string names = std::string(2048, 'x') +
      " tgme_widget_message&#32;tgme_widget_message_forwarded_from&Tab;"
      "tgme_widget_message_repl&#121; js-message_reply_text "
      "tgme_widget_message_text_extra tgme_widget_message_text&#256;";
  assert(classes.decode({names.data(), names.size()}, budget));
  assert(classes.message && classes.forwarded && classes.reply && classes.replyText);
  assert(!classes.text && budget.steps <= names.size());

  const std::string html =
      "<html><body><section class='js-message_history&#32;tgme_channel_history'>"
      "<div class='tgme_widget_message' data-post='vmroficial/123'>"
      "<time datetime='2026-01-01T00:00:00Z'></time></div></section></body></html>";
  tg::Page page;
  tg::Diagnostics diag;
  assert(tg::parsePage(html.data(), html.size(), page, &diag));
  assert(page.posts == 1 && page.newestId == 123 && !page.eventId);
  for (const char *bad : {"&bogus;", "\xc0\x80"}) {
    std::string invalid = html;
    invalid.insert(invalid.find("'>"), " " + std::string(128, 'x') + bad);
    assert(!tg::parsePage(invalid.data(), invalid.size(), page, &diag));
    assert(!page.posts && !page.eventId);
  }
  tg::detail::ParseBudget expired;
  expired.beforeDeadline = [](int64_t) { return false; };
  tg::detail::Classes interrupted;
  assert(!interrupted.decode({names.data(), names.size()}, expired));
  assert(expired.expired && expired.steps == 1024);
}
