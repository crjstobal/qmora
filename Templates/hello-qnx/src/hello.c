/*
 * hello: the first program qMora builds and runs on a QNX 8.0 target.
 * It prints things only QNX can answer: the system page, thread priority and clock tick.
 */
#include <pthread.h>
#include <sched.h>
#include <stdio.h>
#include <sys/syspage.h>
#include <sys/utsname.h>
#include <time.h>
#include <unistd.h>

int main(void) {
    struct utsname system;
    uname(&system);
    printf("Hello from %s %s on %s (host \"%s\")\n",
           system.sysname, system.release, system.machine, system.nodename);

    /* The system page is QNX's read-only table describing the hardware. */
    printf("CPUs in the system page: %d\n", _syspage_ptr->num_cpu);

    int policy;
    struct sched_param param;
    pthread_getschedparam(pthread_self(), &policy, &param);
    const char *name = policy == SCHED_FIFO ? "FIFO" : policy == SCHED_RR ? "round robin" : "other";
    printf("Process %d, main thread at priority %d (%s scheduling)\n",
           getpid(), param.sched_priority, name);

    struct timespec resolution;
    clock_getres(CLOCK_MONOTONIC, &resolution);
    printf("Clock tick: %ld us\n", resolution.tv_nsec / 1000);
    return 0;
}
