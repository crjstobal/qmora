/*
 * client: finds the "qmora-echo" server and sends it messages at three priorities.
 * For each priority it prints the priority the server ran at (priority inheritance) and
 * the round-trip time of MsgSend(), measured with the CPU's cycle counter.
 */
#include <inttypes.h>
#include <pthread.h>
#include <stdio.h>
#include <string.h>
#include <sys/dispatch.h>
#include <sys/neutrino.h>
#include <sys/syspage.h>
#include <unistd.h>
#include "common.h"

#define ROUNDS 2000

int main(void) {
    int coid = -1;
    for (int attempt = 0; attempt < 50 && coid == -1; attempt++) {
        coid = name_open(SERVICE_NAME, 0);
        if (coid == -1) usleep(100 * 1000);  /* the server may still be starting */
    }
    if (coid == -1) {
        perror("name_open");
        return 1;
    }

    echo_msg_t msg = {0};
    msg.hdr.type = MSG_ECHO;
    strcpy(msg.text, "hello, server");
    echo_reply_t reply;
    if (MsgSend(coid, &msg, sizeof msg, &reply, sizeof reply) == -1) {
        perror("MsgSend");
        return 1;
    }
    printf("client: sent \"%s\", got back \"%s\"\n\n", msg.text, reply.text);

    double cycles_per_us = (double)SYSPAGE_ENTRY(qtime)->cycles_per_sec / 1e6;
    int priorities[] = {10, 25, 40};
    printf("client priority | server ran at | round trip (us): avg   min   max\n");
    for (size_t p = 0; p < sizeof priorities / sizeof priorities[0]; p++) {
        pthread_setschedprio(pthread_self(), priorities[p]);
        uint64_t total = 0, min = UINT64_MAX, max = 0;
        for (int i = 0; i < ROUNDS; i++) {
            uint64_t start = ClockCycles();
            if (MsgSend(coid, &msg, sizeof msg, &reply, sizeof reply) == -1) {
                perror("MsgSend");
                return 1;
            }
            uint64_t elapsed = ClockCycles() - start;
            total += elapsed;
            if (elapsed < min) min = elapsed;
            if (elapsed > max) max = elapsed;
        }
        printf("%15d | %13d | %22.1f %5.1f %5.1f\n", priorities[p], reply.server_priority,
               total / (double)ROUNDS / cycles_per_us, min / cycles_per_us, max / cycles_per_us);
    }
    name_close(coid);
    return 0;
}
