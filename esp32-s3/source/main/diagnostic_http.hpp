#pragma once
#include <cstdint>
#include "esp_http_server.h"

esp_err_t diagnosticJournal(httpd_req_t *request, const uint32_t *missed, uint32_t worstUs);
