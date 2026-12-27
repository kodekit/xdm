// bench-curl ADDRESS CONNECTIONS MEGABYTES FILE [BUFFER]: the same with macOS's own libcurl, one thread per connection.
#include <curl/curl.h>
#include <fcntl.h>
#include <mach/mach.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/resource.h>
#include <sys/time.h>
#include <unistd.h>
static char *url; static int file; static long long share; static long piece = 65536; static _Atomic long long total;
struct lane { long long offset; pthread_t t; };
static size_t take(char *p, size_t a, size_t b, void *u) { struct lane *l = u; pwrite(file, p, a * b, l->offset); l->offset += a * b; total += a * b; return a * b; }
static void *run(void *p) {
    struct lane *l = p; char range[64]; snprintf(range, 64, "%lld-%lld", l->offset, l->offset + share - 1); CURL *c = curl_easy_init(); long version = 0;
    curl_easy_setopt(c, CURLOPT_URL, url); curl_easy_setopt(c, CURLOPT_RANGE, range); curl_easy_setopt(c, CURLOPT_WRITEFUNCTION, take); curl_easy_setopt(c, CURLOPT_WRITEDATA, l);
    curl_easy_setopt(c, CURLOPT_NOSIGNAL, 1L); curl_easy_setopt(c, CURLOPT_BUFFERSIZE, piece); curl_easy_setopt(c, CURLOPT_FOLLOWLOCATION, 1L);
    CURLcode e = curl_easy_perform(c); curl_easy_getinfo(c, CURLINFO_HTTP_VERSION, &version); if (e) printf("error: %s\n", curl_easy_strerror(e)); else if (l->offset <= share) printf("HTTP version %ld\n", version); curl_easy_cleanup(c); return 0;
}
int main(int n, char **a) {
    url = a[1]; int count = atoi(a[2]); long long bytes = atoll(a[3]) << 20; file = open(a[4], O_RDWR | O_CREAT | O_TRUNC, 0644); if (n > 5) piece = atol(a[5]); ftruncate(file, bytes); share = bytes / count;
    struct lane *l = calloc(count, sizeof *l); struct timeval s, e; curl_global_init(CURL_GLOBAL_ALL); gettimeofday(&s, 0);
    for (int i = 0; i < count; i++) { l[i].offset = i * share; pthread_create(&l[i].t, 0, run, &l[i]); } for (int i = 0; i < count; i++) pthread_join(l[i].t, 0);
    gettimeofday(&e, 0); struct rusage u; getrusage(RUSAGE_SELF, &u); task_vm_info_data_t i; mach_msg_type_number_t c = TASK_VM_INFO_COUNT; task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&i, &c);
    double t = e.tv_sec - s.tv_sec + (e.tv_usec - s.tv_usec) / 1e6, cpu = u.ru_utime.tv_sec + u.ru_stime.tv_sec + (u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6;
    printf("curl x%d: %.0f MB in %.2f s = %.0f MB/s, processor %.2f s, memory at the end %.1f MB, at most %.1f MB (%s)\n", count, total / 1e6, t, total / 1e6 / t, cpu, i.phys_footprint / 1048576.0, i.ledger_phys_footprint_peak / 1048576.0, curl_version());
}
