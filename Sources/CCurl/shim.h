// The libcurl that is part of macOS. Swift cannot call functions with a variable number of arguments,
// so the few that XDM needs get a fixed form here.
#pragma once
#include <curl/curl.h>

typedef size_t (*xdm_receiver)(char *, size_t, size_t, void *);

static inline void xdm_set_basics(CURL *curl, long patience) {
    curl_easy_setopt(curl, CURLOPT_PROTOCOLS_STR, "http,https");
    curl_easy_setopt(curl, CURLOPT_HTTP_VERSION, (long)CURL_HTTP_VERSION_1_1);
    curl_easy_setopt(curl, CURLOPT_CONNECTTIMEOUT, patience);
    curl_easy_setopt(curl, CURLOPT_BUFFERSIZE, 65536L);
    curl_easy_setopt(curl, CURLOPT_PATH_AS_IS, 1L);
    curl_easy_setopt(curl, CURLOPT_SUPPRESS_CONNECT_HEADERS, 1L);
    curl_easy_setopt(curl, CURLOPT_NOSIGNAL, 1L);
}
static inline CURLcode xdm_set_text(CURL *curl, CURLoption option, const char *value) { return curl_easy_setopt(curl, option, value); }
static inline void xdm_set_headers(CURL *curl, struct curl_slist *headers) { curl_easy_setopt(curl, CURLOPT_HTTPHEADER, headers); }
static inline void xdm_set_receivers(CURL *curl, xdm_receiver header, xdm_receiver data, void *context) {
    curl_easy_setopt(curl, CURLOPT_HEADERFUNCTION, header);
    curl_easy_setopt(curl, CURLOPT_HEADERDATA, context);
    curl_easy_setopt(curl, CURLOPT_WRITEFUNCTION, data);
    curl_easy_setopt(curl, CURLOPT_WRITEDATA, context);
}
