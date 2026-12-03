/*
 * qmora-load: keeps every CPU of a QNX 8.0 target busy, to see what that does to qmora-rt.
 *
 * It stands in for the heavy, unpredictable part of a modern machine, such as an AI model
 * running inference: one busy thread per CPU, round-robin. qMora runs it at priority 9, just
 * below ordinary programs (10), so the shell and SSH stay usable while every CPU is busy.
 * On QNX the control loop in qmora-rt keeps its timing as long as its priority is above
 * this one; put it at the same priority and it has to queue behind these threads.
 *
 * Prints a line every second so it stops by itself when the SSH session that started it
 * goes away (writing to a closed pipe ends the process).
 *
 * Usage: qmora-load [-t threads] [-p priority]   (defaults: one per CPU, priority 9)
 */
#include <pthread.h>
#include <sched.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <sys/neutrino.h>
#include <sys/syspage.h>

static volatile unsigned long spins;

static void *busy(void *unused) {
    (void)unused;
    for (;;) spins++;
    return NULL;
}

int main(int argc, char **argv) {
    int threads = _syspage_ptr->num_cpu;
    int priority = 9;
    int opt;
    while ((opt = getopt(argc, argv, "t:p:")) != -1) {
        switch (opt) {
        case 't': threads = atoi(optarg); break;
        case 'p': priority = atoi(optarg); break;
        default:
            fprintf(stderr, "usage: %s [-t threads] [-p priority]\n", argv[0]);
            return 2;
        }
    }
    if (threads < 1 || threads > 64 || priority < 1 || priority > 254) {
        fprintf(stderr, "qmora-load: 1-64 threads, priority 1-254\n");
        return 2;
    }

    pthread_attr_t attr;
    pthread_attr_init(&attr);
    pthread_attr_setinheritsched(&attr, PTHREAD_EXPLICIT_SCHED);
    pthread_attr_setschedpolicy(&attr, SCHED_RR);
    struct sched_param param = { .sched_priority = priority };
    pthread_attr_setschedparam(&attr, &param);

    for (int i = 0; i < threads; i++) {
        pthread_t thread;
        int err = pthread_create(&thread, &attr, busy, NULL);
        if (err) { fprintf(stderr, "qmora-load: %s\n", strerror(err)); return 1; }
        char name[16];
        snprintf(name, sizeof name, "busy-%d", i);
        pthread_setname_np(thread, name);
    }

    /* The main thread sits above the busy ones so it can still report and notice SSH closing. */
    pthread_setname_np(0, "main");
    pthread_setschedprio(pthread_self(), priority + 1);
    printf("L threads=%d prio=%d pid=%d\n", threads, priority, getpid());
    for (;;) {
        if (fflush(stdout) == EOF) return 0;
        sleep(1);
        printf("L alive\n");
    }
}
