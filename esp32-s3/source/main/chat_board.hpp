#pragma once
#include <cstdint>

struct ChatBoardMessage {
  char id[37];
  uint32_t sender;
  char name[49];
  char text[513];
  uint16_t scrollPercent = 100;
};

bool chatBoardTake(ChatBoardMessage &message);
void chatBoardDisplayed(const ChatBoardMessage &message);
