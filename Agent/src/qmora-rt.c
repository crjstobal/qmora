/*
 * qmora-rt: the real-time probe qMora runs on a QNX 8.0 target.
 *
 * It measures response latency: how long a control loop takes to start running after an
 * event it must react to. That is the number a real controller cares about: a brake, a
 * robot joint or an infusion pump must react on time, every time, whatever else the
 * machine is doing.
 *
 * Three threads, each with a fixed priority chosen on purpose:
 *   sensor        priority 200  Stands in for a hardware interrupt. A periodic kernel timer
 *                               wakes it; it stamps the time (ClockCycles) and sends the
 *                               control loop a pulse: "new reading, act on it".
 *   control-loop  priority -p   The thread under test, SCHED_FIFO. On each pulse it stamps
 *                (63 default)   the time again: the difference is its response latency.
 *   reporter      priority 12   Collects samples and prints a summary per window.
 *
 * QNX features used on purpose:
 *   - Fixed priorities and SCHED_FIFO: the control loop preempts anything below it.
 *   - Pulses (MsgSendPulse): small, non-blocking kernel messages. The sensor never waits
 *     for the control loop, and the control loop never waits for the reporter, so a slow
 *     reader can never delay a faster, more important writer.
 *   - Kernel timers that deliver pulses (SIGEV_PULSE): every thread has exactly one place
 *     where it blocks, MsgReceivePulse.
 *   - ClockCycles: the free-running cycle counter, for timestamps finer than the clock tick.
 *
 * Why not measure timer lateness? Timers fire on kernel clock ticks, and under emulation
 * those ticks arrive irregularly. Response latency only depends on the scheduler, which
 * is exactly what priorities control, so it is meaningful on QEMU and on real hardware.
 *
 * Output, one line per window, read by qMora over SSH (times in nanoseconds):
 *   I cpus=2 prio=63 sensor_prio=200 reporter_prio=12 period_us=1000 tick_ns=1000000 pid=1234
 *   S n=430 min=12000 avg=40000 max=90000 miss=0 e=430 b=0,3,...
 * The same summary goes to /dev/shmem/qmora-rt.status for qmora-status (the phone app).
 * e counts sensor events in the window and n the responses measured. miss counts responses
 * later than one period plus events never answered: when the control loop is already two
 * events behind (it is not running at all), the sensor drops the new event and counts it as
 * missed instead of queueing pulses without limit. b is a histogram with bucket bounds of
 * 10, 20, 50, 100, 200, 500, 1000, 2000 and 5000 us, the last bucket open.
 *
 * Usage: qmora-rt [-p priority] [-i period_us] [-w window_ms]
 */
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <pthread.h>
#include <sched.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <sys/neutrino.h>
#include <sys/syspage.h>

#define PULSE_EVENT  (_PULSE_CODE_MINAVAIL + 0)
#define PULSE_SAMPLE (_PULSE_CODE_MINAVAIL + 1)
#define PULSE_REPORT (_PULSE_CODE_MINAVAIL + 2)
#define PULSE_TIMER  (_PULSE_CODE_MINAVAIL + 3)
#define SENSOR_PRIORITY   200
#define REPORTER_PRIORITY 12

/* The latest summary also goes to shared memory, where qmora-status serves it to the phone. */
static void publish(const char *text) {
    int fd = open("/dev/shmem/qmora-rt.status", O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (fd == -1) return;
    (void)!write(fd, text, strlen(text));
    close(fd);
}

static const long bucket_us[] = { 10, 20, 50, 100, 200, 500, 1000, 2000, 5000 };
#define BUCKETS (sizeof bucket_us / sizeof bucket_us[0] + 1)

static int control_priority = 63;
static long period_ns = 1000000;
static uint64_t cycles_per_sec;
static int control_connection;   /* sensor -> control loop */
/* Shared counters: events fired by the timer, sent to and handled by the control loop, and
 * dropped because it had fallen behind. */
static atomic_long fired, sent, handled, dropped;
#define MAX_BACKLOG 2
static int reporter_connection;  /* control loop -> reporter */

/* A private channel and a connection to it, for pulses between threads of this process. */
static int open_channel(int *connection) {
    int channel = ChannelCreate(_NTO_CHF_PRIVATE);
    *connection = ConnectAttach(0, 0, channel, _NTO_SIDE_CHANNEL, 0);
    if (channel == -1 || *connection == -1) { perror("qmora-rt: channel"); exit(1); }
    return channel;
}

/* A kernel timer that sends a pulse to `connection` every `ns`. */
static void start_timer(int connection, int priority, int code, long ns) {
    struct sigevent event;
    SIGEV_PULSE_INIT(&event, connection, priority, code, 0);
    timer_t timer;
    if (timer_create(CLOCK_MONOTONIC, &event, &timer) == -1) { perror("qmora-rt: timer"); exit(1); }
    struct itimerspec every = {
        .it_value    = { .tv_sec = ns / 1000000000, .tv_nsec = ns % 1000000000 },
        .it_interval = { .tv_sec = ns / 1000000000, .tv_nsec = ns % 1000000000 },
    };
    if (timer_settime(timer, 0, &every, NULL) == -1) { perror("qmora-rt: timer_settime"); exit(1); }
}

/* Starts a SCHED_FIFO thread at a fixed priority, set before it runs. */
static void start_thread(void *(*body)(void *), int priority) {
    pthread_attr_t attr;
    pthread_attr_init(&attr);
    pthread_attr_setinheritsched(&attr, PTHREAD_EXPLICIT_SCHED);
    pthread_attr_setschedpolicy(&attr, SCHED_FIFO);
    struct sched_param param = { .sched_priority = priority };
    pthread_attr_setschedparam(&attr, &param);
    pthread_t thread;
    int err = pthread_create(&thread, &attr, body, NULL);
    if (err) { fprintf(stderr, "qmora-rt: thread: %s\n", strerror(err)); exit(1); }
}

/* The low 31 bits of the cycle counter fit in a pulse; differences stay correct as long
 * as they are shorter than 2^31 cycles (tens of seconds at typical counter rates). */
static int stamp(void) { return (int)(ClockCycles() & 0x7fffffff); }

static void *sensor(void *unused) {
    (void)unused;
    pthread_setname_np(0, "sensor");
    int self;
    int channel = open_channel(&self);
    start_timer(self, SENSOR_PRIORITY, PULSE_TIMER, period_ns);
    for (;;) {
        struct _pulse pulse;
        if (MsgReceivePulse(channel, &pulse, sizeof pulse, NULL) == -1) continue;
        atomic_fetch_add(&fired, 1);
        /* A control loop two events behind is not running: this event can only be answered
         * late. Count it as missed rather than queue pulses the kernel would keep forever. */
        if (atomic_load(&sent) - atomic_load(&handled) >= MAX_BACKLOG) {
            atomic_fetch_add(&dropped, 1);
            continue;
        }
        /* The pulse carries its own timestamp and is delivered at the control loop's
         * priority: the kernel makes that thread ready right away. */
        if (MsgSendPulse(control_connection, control_priority, PULSE_EVENT, stamp()) == -1) {
            atomic_fetch_add(&dropped, 1);
            continue;
        }
        atomic_fetch_add(&sent, 1);
    }
    return NULL;
}

static int control_channel;

static void *control_loop(void *unused) {
    (void)unused;
    pthread_setname_np(0, "control-loop");
    for (;;) {
        struct _pulse pulse;
        if (MsgReceivePulse(control_channel, &pulse, sizeof pulse, NULL) == -1) continue;
        atomic_fetch_add(&handled, 1);
        uint64_t cycles = (uint64_t)((stamp() - pulse.value.sival_int) & 0x7fffffff);
        uint64_t ns = cycles * 1000000000ull / cycles_per_sec;
        if (ns > INT_MAX) ns = INT_MAX;
        /* The control work would go here. Then hand the sample to the reporter. */
        MsgSendPulse(reporter_connection, REPORTER_PRIORITY, PULSE_SAMPLE, (int)ns);
    }
    return NULL;
}

int main(int argc, char **argv) {
    int window_ms = 250;
    int opt;
    while ((opt = getopt(argc, argv, "p:i:w:")) != -1) {
        switch (opt) {
        case 'p': control_priority = atoi(optarg); break;
        case 'i': period_ns = atol(optarg) * 1000L; break;
        case 'w': window_ms = atoi(optarg); break;
        default:
            fprintf(stderr, "usage: %s [-p priority] [-i period_us] [-w window_ms]\n", argv[0]);
            return 2;
        }
    }
    if (control_priority < 1 || control_priority >= SENSOR_PRIORITY || period_ns < 100000 || window_ms < 50) {
        fprintf(stderr, "qmora-rt: priority 1-%d, period >= 100 us, window >= 50 ms\n", SENSOR_PRIORITY - 1);
        return 2;
    }
    cycles_per_sec = SYSPAGE_ENTRY(qtime)->cycles_per_sec;

    /* This thread becomes the reporter, below everything it measures. */
    pthread_setname_np(0, "reporter");
    pthread_setschedprio(pthread_self(), REPORTER_PRIORITY);
    int reporter_channel = open_channel(&reporter_connection);
    control_channel = open_channel(&control_connection);
    start_timer(reporter_connection, REPORTER_PRIORITY, PULSE_REPORT, window_ms * 1000000L);
    start_thread(control_loop, control_priority);
    start_thread(sensor, SENSOR_PRIORITY);

    struct _clockperiod tick = { 0, 0 };
    if (ClockPeriod(CLOCK_REALTIME, NULL, &tick, 0) == -1) tick.nsec = 0;
    printf("I cpus=%d prio=%d sensor_prio=%d reporter_prio=%d period_us=%ld tick_ns=%lu pid=%d\n",
           _syspage_ptr->num_cpu, control_priority, SENSOR_PRIORITY, REPORTER_PRIORITY,
           period_ns / 1000, (unsigned long)tick.nsec, getpid());
    fflush(stdout);

    long n = 0, miss = 0;
    int64_t min = INT64_MAX, max = 0, sum = 0;
    long buckets[BUCKETS] = { 0 };
    for (;;) {
        struct _pulse pulse;
        if (MsgReceivePulse(reporter_channel, &pulse, sizeof pulse, NULL) == -1) {
            if (errno == EINTR) continue;
            perror("qmora-rt: receive");
            return 1;
        }
        if (pulse.code == PULSE_SAMPLE) {
            int64_t ns = pulse.value.sival_int;
            n++;
            sum += ns;
            if (ns < min) min = ns;
            if (ns > max) max = ns;
            if (ns > period_ns) miss++;
            size_t b = 0;
            while (b < BUCKETS - 1 && ns >= bucket_us[b] * 1000) b++;
            buckets[b]++;
        } else if (pulse.code == PULSE_REPORT) {
            long events = atomic_exchange(&fired, 0);
            miss += atomic_exchange(&dropped, 0);
            printf("S n=%ld min=%lld avg=%lld max=%lld miss=%ld e=%ld b=", n,
                   (long long)(n ? min : 0), (long long)(n ? sum / n : 0), (long long)max, miss, events);
            for (size_t b = 0; b < BUCKETS; b++) printf(b ? ",%ld" : "%ld", buckets[b]);
            printf("\n");
            char summary[160];
            snprintf(summary, sizeof summary, "prio=%d n=%ld min=%lld avg=%lld max=%lld miss=%ld\n",
                     control_priority, n, (long long)(n ? min : 0), (long long)(n ? sum / n : 0),
                     (long long)max, miss);
            publish(summary);
            /* If SSH went away, stdout is gone: stop instead of running forever. */
            if (fflush(stdout) == EOF) return 0;
            n = miss = 0; min = INT64_MAX; max = sum = 0;
            memset(buckets, 0, sizeof buckets);
        }
    }
}
