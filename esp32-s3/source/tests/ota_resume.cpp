#include "../main/ota_transfer.hpp"
#include "../main/http_failure.hpp"
#include <cassert>
#include <vector>
#include <iostream>
#include <fstream>
#include <iterator>

int main(int argc, char **argv) {
  using namespace ota_transfer;
  assert(suffix("bytes 131072-5795135/5795136",131072,5795136,5664064));
  assert(suffix("bytes 5-5/6",5,6,-1));
  for (auto value : {"bytes 0-5/6","bytes 4-4/6","bytes 4-5/7","bytes 4-5/6 junk","bytes 4-5/*",""})
    assert(!suffix(value,4,6,2));
  assert(!suffix("bytes 4-5/6",4,6,6));
  assert(!suffix("bytes 0-5/6",0,6,6));
  assert(http_failure::classify("Daily ledger merge failed.")==http_failure::Cause::DailyMerge);
  assert(argc == 2);
  std::ifstream file(argv[1],std::ios::binary);
  std::vector<uint8_t> original((std::istreambuf_iterator<char>(file)),{});
  assert(original.size()>windowBytes*2);
  std::vector<uint8_t> received(original.size());
  const size_t breaks[]={1,windowBytes-17,windowBytes,original.size()-1};
  size_t pos=0;
  unsigned attempts=0;
  for(size_t base=0;base<original.size();base+=windowBytes){
    auto read=[&](uint8_t *out,size_t want)->int{
      if(attempts<4 && pos==breaks[attempts]) {
        std::memset(out,0xab,want);
        return attempts%2 ? -1 : 0;
      }
      const size_t n=std::min(want,attempts<4 ? breaks[attempts]-pos : original.size()-pos);
      std::memcpy(out,original.data()+pos,n);
      pos+=n;
      return int(n);
    };
    auto reconnect=[&](uint32_t offset,unsigned attempt){
      return offset==breaks[attempt-1] && offset==pos;
    };
    assert(fill(received.data()+base,std::min(windowBytes,original.size()-base),uint32_t(base),attempts,read,reconnect));
  }
  assert(attempts==4 && received==original);
  auto broken=[](uint8_t*,size_t){return -1;};
  unsigned calls=0;
  attempts=0;
  assert(!fill(received.data(),10,0,attempts,broken,[&](uint32_t,unsigned){++calls;return true;}));
  assert(calls==maxResumes);
  attempts=0;
  assert(!fill(received.data(),10,0,attempts,broken,[](uint32_t,unsigned){return false;}));
  assert(attempts==1);
  std::cout<<"PASS 4 interruptions, exact "<<received.size()<<" bytes, invalid ranges and retry bounds\n";
}
