/*
 * server: registers the name "qmora-echo" and answers every message it receives.
 *
 * QNX message passing is synchronous: the client is blocked from MsgSend() until the server
 * calls MsgReply(). While the server works on a message, its thread runs at the client's
 * priority (priority inheritance), so a low-priority server never delays an urgent client.
 */
#include <ctype.h>
#include <errno.h>
#include <pthread.h>
#include <stdio.h>
#include <string.h>
#include <sys/dispatch.h>
#include <sys/neutrino.h>
#include "common.h"

int main(void) {
    name_attach_t *attach = name_attach(NULL, SERVICE_NAME, 0);
    if (attach == NULL) {
        perror("name_attach");
        return 1;
    }
    printf("server: listening as \"%s\" on channel %d\n", SERVICE_NAME, attach->chid);
    fflush(stdout);

    for (;;) {
        union {
            struct _pulse pulse;
            echo_msg_t echo;
        } msg;
        int rcvid = MsgReceive(attach->chid, &msg, sizeof msg, NULL);
        if (rcvid == -1) {
            perror("MsgReceive");
            break;
        }
        if (rcvid == 0) {  /* a pulse: a tiny, non-blocking notification */
            if (msg.pulse.code == _PULSE_CODE_DISCONNECT) ConnectDetach(msg.pulse.scoid);
            continue;
        }
        if (msg.echo.hdr.type == _IO_CONNECT) {  /* name_open() from a new client */
            MsgReply(rcvid, EOK, NULL, 0);
            continue;
        }
        if (msg.echo.hdr.type != MSG_ECHO) {
            MsgError(rcvid, ENOSYS);
            continue;
        }

        echo_reply_t reply;
        int policy;
        struct sched_param param;
        pthread_getschedparam(pthread_self(), &policy, &param);
        reply.server_priority = param.sched_priority;
        for (size_t i = 0; i < sizeof reply.text; i++) {
            reply.text[i] = (char)toupper((unsigned char)msg.echo.text[i]);
            if (msg.echo.text[i] == '\0') break;
        }
        reply.text[sizeof reply.text - 1] = '\0';
        MsgReply(rcvid, EOK, &reply, sizeof reply);
    }
    name_detach(attach, 0);
    return 0;
}
