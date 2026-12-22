#include "../main/sky_motion.hpp"
#include "../main/quota_recovery.hpp"
#include "../main/sky_palette.hpp"
#include "../main/star_motion.hpp"
#include <cassert>
#include <cstdio>
int main() {
  using namespace sky_motion;
  assert(approach(199950,50,37)==50 && approach(50,199950,37)==199950);
  assert(approach(0,90000,5000)==600);
  unsigned p=0;
  for(int frame=0;frame<500;++frame) p=approach(p,100000,37);
  assert(p==100000);
  quota_provider::State feed;
  assert(!feed.observe(0,false,1));
  assert(!feed.observe(100,true,1000));
  assert(feed.observe(100,false,16000));
  assert(!feed.observe(100,false,17000));
  assert(!feed.observe(0,false,20000));
  assert(!feed.observe(100,false,21000));
  assert(!feed.observe(100,false,36000)); // loss of a source is not a reset
  assert(skipUs(37000)==0 && 150000-skipUs(150000)==55000);
  Shower sh;
  assert(!sh.trigger(2,0,30) && sh.trigger(3,5,30));
  assert(sh.active(64,30) && !sh.active(65,30));
  assert(!sh.trigger(4,1354,30) && sh.trigger(3,1355,30));
  assert(wakeX(50,0)==49 && wakeX(50,49)==0);
  assert(eclipse(0)==0 && eclipse(255)==0 && eclipse(128)>=254);
  quota_recovery::ProviderTransition t;
  uint32_t pos=21000; uint8_t tint=0;
  t.begin(pos,tint);
  for(int i=0;i<79;++i) {
    unsigned old=pos;
    t.advance(37,15000,255,pos,tint);
    assert(pos<=old && old-pos<=120);
    if (i==39) {
      const unsigned held=pos;
      t.begin(pos,tint);
      t.advance(0,15000,255,pos,tint);
      assert(held==pos);
    }
  }
  while(t.active()) t.advance(37,15000,255,pos,tint);
  assert(pos==15000 && tint==255);
  quota_recovery::Motion sunrise;
  sunrise.begin(100000,0);
  unsigned peak=0;
  for(int i=0;i<50;++i) {
    pos=sunrise.advance(37,0);
    unsigned value=dawn(sunrise.progress());
    if(value>peak) peak=value;
    assert(pos<200000);
  }
  assert(!pos && !sunrise.active() && peak>=250);
  for(unsigned i=0;i<256;++i) {
    uint8_t rgb[]={50,80,255};
    sky_palette::apply(rgb,0,false,uint8_t(i),sky_palette::codexDefault,0xff6600u,0);
    assert(!rgb[0] && !rgb[1] && !rgb[2]);
  }
  for(unsigned n=0;n<50;++n)
    for(unsigned i=0;i<3000;++i)
      assert(star_motion::detail::gain(i*256,star_motion::detail::seed(n,7))<=387);
  puts("PASS sky phase, eclipse, refill, black night, stars, showers and late frames");
}
