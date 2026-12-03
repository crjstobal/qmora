/*
 * qmora_dev: a minimal QNX resource manager that adds /dev/qmora to the file system.
 *
 * On QNX, drivers, file systems and the network stack are ordinary processes like this one.
 * The microkernel turns open(), read() and write() on /dev/qmora into messages for this
 * process, which answers them. If it crashes, only /dev/qmora goes away: the OS keeps running.
 *
 * Reading /dev/qmora returns the last text written to it, and how many reads it has served.
 */
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
/* sys/iofunc.h must come before sys/dispatch.h: it makes RESMGR_OCB_T an iofunc_ocb_t. */
#include <sys/iofunc.h>
#include <sys/dispatch.h>
#include <sys/stat.h>

#define DEVICE_PATH "/dev/qmora"

static char stored[256] = "Hello from a QNX resource manager";
static char contents[320];
static unsigned reads_served;

static resmgr_connect_funcs_t connect_funcs;
static resmgr_io_funcs_t io_funcs;
static iofunc_attr_t attr;

static void refresh_contents(void) {
    snprintf(contents, sizeof contents, "%s (read #%u)\n", stored, reads_served);
    attr.nbytes = strlen(contents);
}

static int io_read(resmgr_context_t *ctp, io_read_t *msg, RESMGR_OCB_T *ocb) {
    int status = iofunc_read_verify(ctp, msg, ocb, NULL);
    if (status != EOK) return status;
    if ((msg->i.xtype & _IO_XTYPE_MASK) != _IO_XTYPE_NONE) return ENOSYS;

    if (ocb->offset == 0) {  /* a new read from the start: count it */
        reads_served++;
        refresh_contents();
    }
    size_t left = ocb->offset < (off_t)attr.nbytes ? attr.nbytes - ocb->offset : 0;
    size_t nbytes = left < _IO_READ_GET_NBYTES(msg) ? left : _IO_READ_GET_NBYTES(msg);
    if (nbytes == 0) {
        _IO_SET_READ_NBYTES(ctp, 0);
        return _RESMGR_NPARTS(0);
    }
    SETIOV(ctp->iov, contents + ocb->offset, nbytes);
    _IO_SET_READ_NBYTES(ctp, nbytes);
    ocb->offset += nbytes;
    return _RESMGR_NPARTS(1);
}

static int io_write(resmgr_context_t *ctp, io_write_t *msg, RESMGR_OCB_T *ocb) {
    int status = iofunc_write_verify(ctp, msg, ocb, NULL);
    if (status != EOK) return status;
    if ((msg->i.xtype & _IO_XTYPE_MASK) != _IO_XTYPE_NONE) return ENOSYS;

    size_t nbytes = _IO_WRITE_GET_NBYTES(msg);
    size_t keep = nbytes < sizeof stored - 1 ? nbytes : sizeof stored - 1;
    /* The data follows the message header; resmgr_msgget() copies it out of the client. */
    if (resmgr_msgget(ctp, stored, keep, sizeof msg->i) == -1) return errno;
    stored[keep] = '\0';
    while (keep > 0 && (stored[keep - 1] == '\n' || stored[keep - 1] == '\r')) stored[--keep] = '\0';
    refresh_contents();
    printf("qmora_dev: someone wrote \"%s\"\n", stored);
    fflush(stdout);

    _IO_SET_WRITE_NBYTES(ctp, nbytes);
    return _RESMGR_NPARTS(0);
}

int main(void) {
    dispatch_t *dpp = dispatch_create();
    if (dpp == NULL) {
        perror("dispatch_create");
        return 1;
    }

    iofunc_func_init(_RESMGR_CONNECT_NFUNCS, &connect_funcs, _RESMGR_IO_NFUNCS, &io_funcs);
    io_funcs.read = io_read;
    io_funcs.write = io_write;
    iofunc_attr_init(&attr, S_IFCHR | 0666, NULL, NULL);
    refresh_contents();

    resmgr_attr_t resmgr_attr = {.nparts_max = 1, .msg_max_size = 2048};
    if (resmgr_attach(dpp, &resmgr_attr, DEVICE_PATH, _FTYPE_ANY, 0,
                      &connect_funcs, &io_funcs, &attr) == -1) {
        perror("resmgr_attach (are you root?)");
        return 1;
    }
    printf("qmora_dev: serving %s\n", DEVICE_PATH);
    fflush(stdout);

    dispatch_context_t *ctp = dispatch_context_alloc(dpp);
    for (;;) {
        ctp = dispatch_block(ctp);
        if (ctp == NULL) {
            perror("dispatch_block");
            return 1;
        }
        dispatch_handler(ctp);
    }
}
