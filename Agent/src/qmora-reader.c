/*
 * qmora-reader: the client in qMora's Resilience demo. Reads /dev/qmora-sensor every
 * 20 ms, like an application that depends on a driver, and reports what it sees:
 *
 *   H ok=50 err=0 pid=1234 value=21.53      every 250 ms: reads that worked and failed
 *   D t_ms=8125 error=No such file or directory      the driver stopped answering
 *   U t_ms=8164 down_ms=39 failed=2 pid=1301          it answers again (maybe a new pid)
 *   D ... error=restarted between reads / U ... max=1   the driver died and came back (new pid)
 *                                                      between two reads: no read failed, and
 *                                                      down_ms is an upper bound (the gap between reads)
 *
 * Usage: qmora-reader [-i interval_ms]
 */
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#define DEVICE "/dev/qmora-sensor"

/* The latest state also goes to shared memory, where qmora-status serves it to the phone. */
static void publish(const char *text) {
    int fd = open("/dev/shmem/qmora-reader.status", O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (fd == -1) return;
    (void)!write(fd, text, strlen(text));
    close(fd);
}

static double now_ms(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec * 1000.0 + t.tv_nsec / 1e6;
}

/* One read of the sensor. Returns 0 and fills pid/value, or an errno. */
static int read_sensor(int *pid, double *value) {
    int fd = open(DEVICE, O_RDONLY);
    if (fd == -1) return errno;
    char line[128] = { 0 };
    ssize_t n = read(fd, line, sizeof line - 1);
    int error = n <= 0 ? (n == 0 ? EIO : errno) : 0;
    close(fd);
    if (error) return error;
    if (sscanf(line, "value=%lf pid=%d", value, pid) != 2) return EIO;
    return 0;
}

int main(int argc, char **argv) {
    int interval_ms = 20;
    int opt;
    while ((opt = getopt(argc, argv, "i:")) != -1) {
        if (opt == 'i') interval_ms = atoi(optarg);
    }
    if (interval_ms < 1) interval_ms = 1;

    double start = now_ms(), last_report = start, down_since = 0, last_ok = 0;
    int ok = 0, failed = 0, failed_while_down = 0, pid = 0;
    double value = 0;
    int down = 0, outages = 0;
    double last_down_ms = -1;

    for (;;) {
        int sensor_pid = 0;
        double sensor_value = 0;
        int error = read_sensor(&sensor_pid, &sensor_value);
        double t = now_ms();
        if (error == 0) {
            ok++;
            if (!down && pid != 0 && sensor_pid != pid) {
                /* A new driver process answered without any read failing: ham restarted it
                   faster than our read interval. Still an outage, just a short one. */
                outages++;
                printf("D t_ms=%.0f error=restarted between reads\n", last_ok - start);
                printf("U t_ms=%.0f down_ms=%.0f failed=0 pid=%d max=1\n", t - start, t - last_ok, sensor_pid);
                last_down_ms = t - last_ok;
            }
            last_ok = t;
            if (down) {
                printf("U t_ms=%.0f down_ms=%.0f failed=%d pid=%d\n", t - start, t - down_since, failed_while_down, sensor_pid);
                last_down_ms = t - down_since;
                down = 0;
            }
            pid = sensor_pid;
            value = sensor_value;
        } else {
            failed++;
            if (!down) {
                down = 1;
                down_since = t;
                outages++;
                failed_while_down = 0;
                printf("D t_ms=%.0f error=%s\n", t - start, strerror(error));
            }
            failed_while_down++;
        }
        if (t - last_report >= 250) {
            printf("H ok=%d err=%d pid=%d value=%.2f\n", ok, failed, down ? 0 : pid, value);
            char state[160];
            snprintf(state, sizeof state, "up=%d ok=%d err=%d pid=%d value=%.2f outages=%d last_down_ms=%.0f\n",
                     !down, ok, failed, down ? 0 : pid, value, outages, last_down_ms);
            publish(state);
            ok = failed = 0;
            last_report = t;
        }
        /* If SSH went away, stdout is gone: stop instead of running forever. */
        if (fflush(stdout) == EOF) return 0;
        usleep(interval_ms * 1000);
    }
}
