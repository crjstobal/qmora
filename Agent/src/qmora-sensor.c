/*
 * qmora-sensor: a tiny "driver" for qMora's Resilience demo.
 *
 * On QNX a driver is an ordinary process: a resource manager that takes over a path and
 * answers the open, read and write messages clients send to it. This one serves
 * /dev/qmora-sensor; every read returns one line with a simulated sensor value and the
 * driver's own process ID, so a client can tell when it has been restarted.
 *
 * Kill it (slay -s SIGSEGV qmora-sensor) and only this process dies: the kernel, the file
 * system, the network and every other driver keep running. With qmora-guard, the High
 * Availability Manager (ham) starts it again within milliseconds.
 *
 * Usage: qmora-sensor
 */
#include <errno.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <sys/iofunc.h>
#include <sys/dispatch.h>

#define DEVICE "/dev/qmora-sensor"

static resmgr_connect_funcs_t connect_funcs;
static resmgr_io_funcs_t io_funcs;
static iofunc_attr_t attr;
static struct timespec started;

static int io_read(resmgr_context_t *ctp, io_read_t *msg, iofunc_ocb_t *ocb) {
    int status = iofunc_read_verify(ctp, msg, ocb, NULL);
    if (status != EOK) return status;
    if ((msg->i.xtype & _IO_XTYPE_MASK) != _IO_XTYPE_NONE) return ENOSYS;

    struct timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);
    double seconds = (now.tv_sec - started.tv_sec) + (now.tv_nsec - started.tv_nsec) / 1e9;
    char line[96];
    int length = snprintf(line, sizeof line, "value=%.2f pid=%d uptime_ms=%.0f\n",
                          20.0 + 5.0 * sin(seconds), getpid(), seconds * 1000.0);

    /* One line per open: the first read gets it, the next read gets end-of-file. */
    int remaining = length - (int)ocb->offset;
    int count = remaining > 0 ? (remaining < (int)msg->i.nbytes ? remaining : (int)msg->i.nbytes) : 0;
    _IO_SET_READ_NBYTES(ctp, count);
    if (count > 0) {
        ocb->offset += count;
        SETIOV(ctp->iov, line + ocb->offset - count, count);
        return _RESMGR_NPARTS(1);
    }
    return _RESMGR_NPARTS(0);
}

int main(void) {
    clock_gettime(CLOCK_MONOTONIC, &started);
    dispatch_t *dpp = dispatch_create();
    if (dpp == NULL) { perror("qmora-sensor: dispatch_create"); return EXIT_FAILURE; }

    iofunc_func_init(_RESMGR_CONNECT_NFUNCS, &connect_funcs, _RESMGR_IO_NFUNCS, &io_funcs);
    io_funcs.read = io_read;
    iofunc_attr_init(&attr, S_IFCHR | 0444, NULL, NULL);

    if (resmgr_attach(dpp, NULL, DEVICE, _FTYPE_ANY, 0, &connect_funcs, &io_funcs, &attr) == -1) {
        perror("qmora-sensor: resmgr_attach");
        return EXIT_FAILURE;
    }
    printf("qmora-sensor: serving %s (pid %d)\n", DEVICE, getpid());
    fflush(stdout);

    dispatch_context_t *ctp = dispatch_context_alloc(dpp);
    for (;;) {
        if ((ctp = dispatch_block(ctp)) == NULL) { perror("qmora-sensor: dispatch_block"); return EXIT_FAILURE; }
        dispatch_handler(ctp);
    }
}
