#include "../main/cloud_motion.hpp"
#include <cassert>
#include <cstdio>
using cloud_motion::Pixel;

int main() {
  // A dim edge pixel in the Codex artwork, with darker rows above/below.
  const auto reader = [](int x, int y) -> Pixel {
    assert(x >= 0 && x < 9 && y >= 0 && y < 12);
    if (y != 3) return {1,3,8,0,false};
    if (x == 4) return {12,18,26,96,false};
    if (x == 1) return {255,255,255,1,false};
    return {3,13,32,0,false};
  };
  const auto mask = [&](int x, int y) { return reader(x,y).type; };
  for (int shift=-256; shift<=256; ++shift) {
    for (int x=3; x<=5; ++x) {
      cloud_motion::Layer layer;
      auto px=cloud_motion::sample(x,3,9,12,shift,reader,mask,&layer);
      const int distance=(x-4)*256-shift;
      const int weight=256-(distance<0 ? -distance : distance);
      assert(layer.coverage==unsigned(weight>0 ? weight : 0));
      if (layer.coverage) {
        assert(layer.sky.b==32 && px.type==96 && px.b==26);
        assert(layer.over(layer.sky.b,px.b/2)==32);
        assert(layer.over(32,232)==32+(200*weight+128)/256);
      } else assert(px.b==32 && px.type==0);
    }
    auto star=cloud_motion::sample(1,3,9,12,shift,reader,mask);
    assert(star.type==1 && !star.changed);
  }
  puts("PASS cloud edges in both directions including fractional coverage");
}
