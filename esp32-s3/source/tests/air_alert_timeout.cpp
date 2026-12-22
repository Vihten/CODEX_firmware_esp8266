#include "../main/air_alert.hpp"

using air_alert::detail::municipalReadDeadline;
constexpr int64_t pollEnd = air_alert::kPollBudgetMs * 1000;
constexpr int64_t pageEnd = 6500000;

// Each call represents another 4 KiB of parsed municipal response body.
static_assert(municipalReadDeadline(5000000, pageEnd, pollEnd, 1000000) == 5000000);
static_assert(municipalReadDeadline(5000000, pageEnd, pollEnd, 5000000) == 5000000);
static_assert(municipalReadDeadline(5000000, pageEnd, pollEnd, 5000001) == 5000000);
constexpr auto extended = municipalReadDeadline(6400000, pageEnd, pollEnd, 6300000);
static_assert(extended == 7050000);
static_assert(municipalReadDeadline(extended, pageEnd, pollEnd, 7000000) == 7500000);
static_assert(municipalReadDeadline(7500000, pageEnd, pollEnd, 7499999) == 7500000);
// A later page already bounded by the poll retains its existing allowance.
static_assert(municipalReadDeadline(7400000, pollEnd, pollEnd, 7300000) == 7900000);
static_assert(municipalReadDeadline(pollEnd, pollEnd, pollEnd, 7999999) == pollEnd);

int main() {}
