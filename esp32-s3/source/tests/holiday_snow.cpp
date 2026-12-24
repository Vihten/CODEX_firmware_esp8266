#include "../main/holiday_snow.hpp"
#include <cstdio>
#include <cassert>

int main() {
  using namespace holiday_snow;
  for (unsigned alpha=0;alpha<=256;++alpha) {
    assert(blend(10,145,alpha)>=10 && blend(10,145,alpha)<=145);
    assert(blend(200,145,alpha)==200 && blend(0,0,alpha)==0);
    const int a=blend(0,160,alpha), b=blend(0,160,256-alpha);
    assert(std::abs(a*a+b*b-160*160)<250);
  }
  // Two minutes, including multiple vertical wraps and wind reversals.
  for(unsigned frame=0;frame<27*120;++frame) {
    unsigned taps=0,total=0;
    const uint64_t t=frame*30ULL*256/27;
    draw(50,20,t,[=](unsigned period,unsigned phase) {
      return int(127*std::sin(6.28318530718*(t/256.0+phase)/period));
    },[&](unsigned x,unsigned y,unsigned peak,unsigned weight) {
      assert(x<50 && y<20 && peak<=190 && weight>0 && weight<=256);
      ++taps; total+=weight;
    });
    assert(taps<=4*flakes && total<=256*flakes && total>12*256);
  }
  puts("PASS snow: 3240 frames, bounded coverage and gamma-correct crossfades");
}
