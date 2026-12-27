// serve PORT FILE: hands out a file over plain HTTP as fast as it goes, whole or in ranges. Only for measuring.
#include <arpa/inet.h>
#include <fcntl.h>
#include <netinet/tcp.h>
#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/uio.h>
#include <unistd.h>
static int file; static off_t size;
static void *serve(void *p) {
    int c = (int)(long)p; char in[16384]; size_t have = 0;
    for (;;) {
        char *end;
        while (in[have] = 0, !(end = strstr(in, "\r\n\r\n"))) { ssize_t n = read(c, in + have, sizeof in - 1 - have); if (n <= 0) { close(c); return 0; } have += n; }
        off_t from = 0, to = size - 1; int part = 0; char *r = strcasestr(in, "\r\nrange: bytes=");
        if (r) { part = 1; from = strtoll(r + 15, &r, 10); if (*r == '-' && r[1] >= '0' && r[1] <= '9') to = strtoll(r + 1, 0, 10); if (to >= size) to = size - 1; }
        char head[512]; int n = snprintf(head, sizeof head, "HTTP/1.1 %s\r\nContent-Type: application/octet-stream\r\nAccept-Ranges: bytes\r\nETag: \"x\"\r\nContent-Length: %lld\r\n", part ? "206 Partial Content" : "200 OK", (long long)(to - from + 1));
        if (part) n += snprintf(head + n, sizeof head - n, "Content-Range: bytes %lld-%lld/%lld\r\n", (long long)from, (long long)to, (long long)size);
        n += snprintf(head + n, sizeof head - n, "\r\n");
        if (write(c, head, n) != n) { close(c); return 0; }
        while (from <= to) { off_t len = to - from + 1; if (sendfile(file, c, from, &len, 0, 0) && len == 0) { close(c); return 0; } from += len; }
        size_t used = end + 4 - in; memmove(in, in + used, have - used); have -= used;
    }
}
int main(int n, char **a) {
    signal(SIGPIPE, SIG_IGN); file = open(a[2], O_RDONLY); struct stat s; fstat(file, &s); size = s.st_size;
    int l = socket(AF_INET, SOCK_STREAM, 0), on = 1; setsockopt(l, SOL_SOCKET, SO_REUSEADDR, &on, sizeof on);
    struct sockaddr_in at = { .sin_family = AF_INET, .sin_port = htons(atoi(a[1])), .sin_addr.s_addr = htonl(INADDR_LOOPBACK) };
    if (bind(l, (void *)&at, sizeof at) || listen(l, 64)) { perror("serve"); return 1; }
    for (;;) { int c = accept(l, 0, 0); pthread_t t; if (c >= 0) { setsockopt(c, IPPROTO_TCP, TCP_NODELAY, &on, sizeof on); pthread_create(&t, 0, serve, (void *)(long)c); pthread_detach(t); } }
}
