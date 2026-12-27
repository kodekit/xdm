// fp PID...            memory as the Activity Monitor counts it: now and the most there ever was, in MB
// fp -w SECONDS PID    the most within that time, looked at every 20 ms, and the processor time used meanwhile
#include <libproc.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <mach/mach_time.h>
static int look(int pid, struct rusage_info_v4 *r) { return proc_pid_rusage(pid, RUSAGE_INFO_V4, (rusage_info_t *)r); }
int main(int n, char **a) {
    struct rusage_info_v4 r, s;
    mach_timebase_info_data_t t; mach_timebase_info(&t);
    if (n > 3 && !strcmp(a[1], "-w")) {
        int pid = atoi(a[3]); double top = 0, sum = 0; int count = 0;
        if (look(pid, &s)) return 1;
        for (int i = 0; i < atof(a[2]) * 50; i++) { if (look(pid, &r)) break; double m = r.ri_phys_footprint / 1048576.0; if (m > top) top = m; sum += m; count++; usleep(20000); }
        printf("most %.1f MB, usual %.1f MB, processor %.2f s\n", top, sum / count, (double)(r.ri_user_time + r.ri_system_time - s.ri_user_time - s.ri_system_time) * t.numer / t.denom / 1e9);
        return 0;
    }
    for (int i = 1; i < n; i++) { if (look(atoi(a[i]), &r)) { printf("gone "); continue; } printf("%.1f MB (most %.1f) ", r.ri_phys_footprint / 1048576.0, r.ri_lifetime_max_phys_footprint / 1048576.0); }
    printf("\n");
}
