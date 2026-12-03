/* Shared by server.c and client.c. */
#ifndef COMMON_H
#define COMMON_H

#include <stdint.h>
#include <sys/iomsg.h>

/* The server registers this name; clients find it with name_open(). */
#define SERVICE_NAME "qmora-echo"

/* Our own message type. Types from _IO_BASE to _IO_MAX belong to the OS. */
#define MSG_ECHO 0x01

typedef struct {
    struct _pulse hdr;  /* type and subtype, shared with pulses and OS messages */
    char text[64];
} echo_msg_t;

typedef struct {
    int server_priority;  /* priority the server thread ran at while handling the message */
    char text[64];
} echo_reply_t;

#endif
