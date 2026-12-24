#include "../main/holiday_tree.hpp"
#include <cassert>
#include <cstdio>
#include <initializer_list>
using namespace holiday_tree;
static_assert(!inSeason(0) && !inSeason(20261223));
static_assert(inSeason(20261224) && inSeason(20261231));
static_assert(inSeason(20270101) && inSeason(20270108));
static_assert(!inSeason(20270109) && !inSeason(20270208));
static_assert(inSeason(20271224) && inSeason(20280108));
int main() {
  for (int wave : {-127,0,127}) {
    bool used[20][50]{};
    int count=0;
    draw(25,17,[=](int period,int phase) {
      assert(phase>=0 && phase<period); return wave;
    },[&](unsigned x,unsigned y,Rgb c) {
      assert(x>=20 && x<30 && y>=10 && y<17);
      assert(!used[y][x] && c.r+c.g+c.b>0);
      used[y][x]=true;
      ++count;
    });
    assert(count==30 && used[16][24] && used[16][25] && used[10][24] && used[10][25]);
  }
  puts("PASS holiday dates, placement and brightness bounds");
}
