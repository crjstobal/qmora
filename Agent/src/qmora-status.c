/*
 * qmora-status: a small, read-only status server for a QNX 8.0 target, read by the qMora
 * iPhone app. It answers `GET /status` on TCP port 8790 with one JSON document:
 *
 *   - the system: hostname, QNX release, CPUs, uptime, free memory
 *   - CPU load per core, measured from the kernel's idle threads
 *   - every process and thread: priority, scheduling policy, state, name and CPU time
 *   - the latest results of qMora's probes (qmora-rt, qmora-reader), if they are running
 *
 * Nothing here can change the target: it only reads. It runs at a low priority on purpose
 * (10 by default): a phone polling it can never delay a control loop at a higher priority.
 *
 * QNX features used on purpose:
 *   - The /proc filesystem and devctl(): DCMD_PROC_INFO for each process, DCMD_PROC_TIDSTATUS
 *     to walk its threads, DCMD_PROC_THREADCTL with _NTO_TCTL_NAME to read thread names.
 *     This is how pidin itself gets its data, without parsing any tool's text output.
 *   - CPU load from the idle threads of procnto (process 1, one per CPU at priority 0): the
 *     share of time a CPU spent idle is its idle thread's running time.
 *   - A kernel timer that delivers a pulse wakes the sampling thread once a second, the
 *     same pattern as qmora-rt.
 *
 * Usage: qmora-status [-p port] [-r priority]
 */
#include <arpa/inet.h>
#include <devctl.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <pthread.h>
#include <stdarg.h>
#include <sched.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/neutrino.h>
#include <sys/procfs.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/states.h>
#include <sys/syspage.h>
#include <sys/utsname.h>
#include <time.h>
#include <unistd.h>

#define MAX_CPUS 64
#define PROBE_FRESH_MS 3000

static pthread_mutex_t load_lock = PTHREAD_MUTEX_INITIALIZER;
static double cpu_load[MAX_CPUS];
static int cpu_count;
static int server_priority;

/* A growing text buffer for the JSON document (QNX's libc has no open_memstream). */
typedef struct { char *data; size_t size, capacity; } Buffer;

static void bprintf(Buffer *b, const char *format, ...) {
    for (;;) {
        va_list args;
        va_start(args, format);
        int n = vsnprintf(b->data + b->size, b->capacity - b->size, format, args);
        va_end(args);
        if (n < 0) return;
        if (b->size + (size_t)n < b->capacity) { b->size += (size_t)n; return; }
        size_t capacity = b->capacity ? b->capacity * 2 : 16384;
        while (capacity <= b->size + (size_t)n) capacity *= 2;
        char *grown = realloc(b->data, capacity);
        if (!grown) return;
        b->data = grown;
        b->capacity = capacity;
    }
}

static uint64_t now_ns(clockid_t clock) {
    struct timespec t;
    clock_gettime(clock, &t);
    return (uint64_t)t.tv_sec * 1000000000ull + (uint64_t)t.tv_nsec;
}

static const char *state_name(unsigned state) {
    static const char *names[] = {
        "DEAD", "RUNNING", "READY", "STOPPED", "SEND", "RECEIVE", "REPLY", "MQ_SEND",
        "MQ_RECEIVE", "WAITPAGE", "SIGSUSPEND", "SIGWAITINFO", "NANOSLEEP", "MUTEX", "CONDVAR",
        "JOIN", "INTR", "SEM", "WAITCTX", "RWLOCK_READ", "RWLOCK_WRITE", "BARRIER", "PIPE",
    };
    return state < sizeof names / sizeof names[0] ? names[state] : "OTHER";
}

static const char *policy_name(unsigned policy) {
    switch (policy) {
    case SCHED_FIFO: return "FIFO";
    case SCHED_RR: return "RR";
    case SCHED_OTHER: return "OTHER";
    case SCHED_SPORADIC: return "SPORADIC";
    default: return "?";
    }
}

/* Length of the valid UTF-8 sequence starting at s, or 0 if it is not one. */
static int utf8_length(const unsigned char *s) {
    int length = s[0] >= 0xF5 ? 0 : s[0] >= 0xF0 ? 4 : s[0] >= 0xE0 ? 3 : s[0] >= 0xC2 ? 2 : 0;
    for (int i = 1; i < length; i++) if ((s[i] & 0xC0) != 0x80) return 0;
    return length;
}

/* Writes s as a JSON string, escaping what JSON requires. A byte that is not valid UTF-8
 * becomes U+FFFD: one odd thread name must not make the phone reject the whole document. */
static void json_string(Buffer *out, const char *s) {
    bprintf(out, "\"");
    for (const unsigned char *p = (const unsigned char *)s; *p;) {
        unsigned char c = *p;
        if (c == '"' || c == '\\') { bprintf(out, "\\%c", c); p++; }
        else if (c < 0x20) { bprintf(out, "\\u%04x", c); p++; }
        else if (c < 0x80) { bprintf(out, "%c", c); p++; }
        else {
            int length = utf8_length(p);
            if (length == 0) { bprintf(out, "\\ufffd"); p++; }
            else { bprintf(out, "%.*s", length, (const char *)p); p += length; }
        }
    }
    bprintf(out, "\"");
}

/* Opens a process's control file. Returns -1 if the process is gone. */
static int open_process(pid_t pid) {
    char path[64];
    snprintf(path, sizeof path, "/proc/%d/ctl", pid);
    return open(path, O_RDONLY);
}

/* Walks a process's threads with DCMD_PROC_TIDSTATUS: it returns the first thread whose id is
 * at least the one asked for, so asking for last + 1 visits them all. */
typedef int (*thread_visitor)(const procfs_status *status, int fd, void *context);

static void each_thread(int fd, thread_visitor visit, void *context) {
    procfs_status status;
    for (pthread_t tid = 1;; tid = status.tid + 1) {
        memset(&status, 0, sizeof status);
        status.tid = tid;
        if (devctl(fd, DCMD_PROC_TIDSTATUS, &status, sizeof status, NULL) != EOK) return;
        if (visit(&status, fd, context)) return;
    }
}

/* Thread names live in the kernel; another process reads them with DCMD_PROC_THREADCTL. */
static void thread_name(int fd, pthread_t tid, char *name, size_t size) {
    procfs_threadctl control;
    memset(&control, 0, sizeof control);
    control.tid = tid;
    control.cmd = _NTO_TCTL_NAME;
    struct _thread_name *request = (struct _thread_name *)control.data;
    request->name_buf_len = sizeof control.data - sizeof *request;
    request->new_name_len = -1; /* read, do not change */
    name[0] = '\0';
    if (devctl(fd, DCMD_PROC_THREADCTL, &control, sizeof control, NULL) == EOK) {
        snprintf(name, size, "%s", request->name_buf);
    }
}

/* ---- CPU load ---------------------------------------------------------------------------- */

struct idle_sample { uint64_t runtime[MAX_CPUS]; int count; };

static int collect_idle(const procfs_status *status, int fd, void *context) {
    (void)fd;
    struct idle_sample *sample = context;
    /* procnto's idle threads: priority 0, one per CPU, the first threads of process 1. */
    if (status->priority == 0 && sample->count < MAX_CPUS) {
        sample->runtime[sample->count++] = status->sutime;
    }
    return sample->count >= cpu_count;
}

static void *sampler(void *unused) {
    (void)unused;
    pthread_setname_np(0, "load-sampler");
    int channel = ChannelCreate(_NTO_CHF_PRIVATE);
    int connection = ConnectAttach(0, 0, channel, _NTO_SIDE_CHANNEL, 0);
    struct sigevent event;
    SIGEV_PULSE_INIT(&event, connection, SIGEV_PULSE_PRIO_INHERIT, _PULSE_CODE_MINAVAIL, 0);
    timer_t timer;
    timer_create(CLOCK_MONOTONIC, &event, &timer);
    struct itimerspec period = { .it_value = { 1, 0 }, .it_interval = { 1, 0 } };
    timer_settime(timer, 0, &period, NULL);

    struct idle_sample previous = { 0 };
    uint64_t previous_at = 0;
    for (;;) {
        int fd = open_process(1);
        struct idle_sample sample = { 0 };
        uint64_t at = now_ns(CLOCK_MONOTONIC);
        if (fd != -1) { each_thread(fd, collect_idle, &sample); close(fd); }
        if (previous_at && sample.count == previous.count) {
            double elapsed = (double)(at - previous_at);
            pthread_mutex_lock(&load_lock);
            for (int cpu = 0; cpu < sample.count; cpu++) {
                double idle = (double)(sample.runtime[cpu] - previous.runtime[cpu]) / elapsed;
                cpu_load[cpu] = idle > 1 ? 0 : idle < 0 ? 1 : 1 - idle;
            }
            pthread_mutex_unlock(&load_lock);
        }
        previous = sample;
        previous_at = at;
        struct _pulse pulse;
        MsgReceivePulse(channel, &pulse, sizeof pulse, NULL);
    }
    return NULL;
}

/* ---- The JSON document ------------------------------------------------------------------- */

struct thread_list { Buffer *out; int first; };

static int write_thread(const procfs_status *status, int fd, void *context) {
    struct thread_list *list = context;
    char name[100];
    thread_name(fd, status->tid, name, sizeof name);
    bprintf(list->out, "%s{\"tid\":%d,\"name\":", list->first ? "" : ",", (int)status->tid);
    json_string(list->out, name);
    bprintf(list->out, ",\"priority\":%u,\"policy\":\"%s\",\"state\":\"%s\",\"cpu\":%u,\"runtime_ms\":%.1f}",
            status->priority, policy_name(status->policy), state_name(status->state),
            status->last_cpu, status->sutime / 1e6);
    list->first = 0;
    return 0;
}

static void write_process(Buffer *out, pid_t pid, int *first) {
    int fd = open_process(pid);
    if (fd == -1) return;
    procfs_info info;
    if (devctl(fd, DCMD_PROC_INFO, &info, sizeof info, NULL) != EOK) { close(fd); return; }

    char path[64], exe[256] = "";
    snprintf(path, sizeof path, "/proc/%d/exefile", pid);
    int exefd = open(path, O_RDONLY);
    if (exefd != -1) {
        ssize_t n = read(exefd, exe, sizeof exe - 1);
        exe[n > 0 ? n : 0] = '\0';
        close(exefd);
    }
    const char *name = strrchr(exe, '/') ? strrchr(exe, '/') + 1 : exe;

    bprintf(out, "%s{\"pid\":%d,\"name\":", *first ? "" : ",", pid);
    json_string(out, *name ? name : "?");
    bprintf(out, ",\"path\":");
    json_string(out, exe);
    bprintf(out, ",\"threads\":[");
    struct thread_list list = { out, 1 };
    each_thread(fd, write_thread, &list);
    bprintf(out, "]}");
    close(fd);
    *first = 0;
}

/* A probe publishes its latest line ("key=value key=value") to /dev/shmem; it is shown only
 * while the probe keeps it fresh. Values are numbers, so they go out as JSON numbers. */
static void write_probe(Buffer *out, const char *key, const char *file, int *first) {
    struct stat info;
    if (stat(file, &info) != 0) return;
    if ((double)time(NULL) - (double)info.st_mtime > PROBE_FRESH_MS / 1000.0) return;
    char line[512];
    FILE *in = fopen(file, "r");
    if (!in) return;
    size_t n = fread(line, 1, sizeof line - 1, in);
    fclose(in);
    line[n] = '\0';
    bprintf(out, "%s\"%s\":{", *first ? "" : ",", key);
    int first_field = 1;
    for (char *save, *field = strtok_r(line, " \n", &save); field; field = strtok_r(NULL, " \n", &save)) {
        char *equals = strchr(field, '=');
        if (!equals) continue;
        *equals = '\0';
        char *end;
        strtod(equals + 1, &end);
        bprintf(out, "%s", first_field ? "" : ",");
        json_string(out, field);
        if (*end == '\0' && end != equals + 1) bprintf(out, ":%s", equals + 1);
        else { bprintf(out, ":"); json_string(out, equals + 1); }
        first_field = 0;
    }
    bprintf(out, "}");
    *first = 0;
}

static char *status_document(size_t *size) {
    Buffer buffer = { 0 }, *out = &buffer;
    struct utsname system;
    uname(&system);
    struct stat proc;
    stat("/proc", &proc); /* on QNX, the size of /proc is the free memory */
    double uptime = (double)(now_ns(CLOCK_MONOTONIC)) / 1e9;

    bprintf(out, "{\"host\":");
    json_string(out, system.nodename);
    bprintf(out, ",\"system\":");
    json_string(out, system.sysname);
    bprintf(out, ",\"release\":");
    json_string(out, system.release);
    bprintf(out, ",\"machine\":");
    json_string(out, system.machine);
    bprintf(out, ",\"cpus\":%d,\"uptime_s\":%.1f,\"free_memory\":%lld,\"time_ms\":%.0f,\"cpu_load\":[",
            cpu_count, uptime, (long long)proc.st_size, now_ns(CLOCK_REALTIME) / 1e6);
    pthread_mutex_lock(&load_lock);
    for (int cpu = 0; cpu < cpu_count; cpu++) bprintf(out, "%s%.3f", cpu ? "," : "", cpu_load[cpu]);
    pthread_mutex_unlock(&load_lock);

    bprintf(out, "],\"server\":{\"pid\":%d,\"priority\":%d},\"probes\":{", getpid(), server_priority);
    int first = 1;
    write_probe(out, "realtime", "/dev/shmem/qmora-rt.status", &first);
    write_probe(out, "resilience", "/dev/shmem/qmora-reader.status", &first);

    bprintf(out, "},\"processes\":[");
    first = 1;
    DIR *dir = opendir("/proc");
    for (struct dirent *entry; dir && (entry = readdir(dir));) {
        char *end;
        long pid = strtol(entry->d_name, &end, 10);
        if (*end == '\0' && pid > 0) write_process(out, (pid_t)pid, &first);
    }
    if (dir) closedir(dir);
    bprintf(out, "]}\n");
    *size = buffer.size;
    return buffer.data;
}

/* ---- HTTP -------------------------------------------------------------------------------- */

static void respond(int client) {
    char request[1024];
    ssize_t n = recv(client, request, sizeof request - 1, 0);
    if (n <= 0) return;
    request[n] = '\0';
    char header[256];
    if (strncmp(request, "GET /status", 11) == 0 || strncmp(request, "GET / ", 6) == 0) {
        size_t size;
        char *body = status_document(&size);
        int length = snprintf(header, sizeof header,
            "HTTP/1.0 200 OK\r\nContent-Type: application/json\r\nContent-Length: %zu\r\n"
            "Cache-Control: no-store\r\nConnection: close\r\n\r\n", size);
        send(client, header, (size_t)length, 0);
        for (size_t sent = 0; sent < size;) {
            ssize_t k = send(client, body + sent, size - sent, 0);
            if (k <= 0) break;
            sent += (size_t)k;
        }
        free(body);
    } else {
        int length = snprintf(header, sizeof header,
            "HTTP/1.0 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
        send(client, header, (size_t)length, 0);
    }
}

int main(int argc, char **argv) {
    int port = 8790, priority = 10;
    for (int opt; (opt = getopt(argc, argv, "p:r:")) != -1;) {
        if (opt == 'p') port = atoi(optarg);
        else if (opt == 'r') priority = atoi(optarg);
        else { fprintf(stderr, "usage: qmora-status [-p port] [-r priority]\n"); return 2; }
    }
    signal(SIGPIPE, SIG_IGN);
    cpu_count = _syspage_ptr->num_cpu < MAX_CPUS ? _syspage_ptr->num_cpu : MAX_CPUS;

    /* Low and fixed: below any control loop, so a phone polling us never delays one. The
     * sampler thread inherits it. */
    server_priority = priority;
    struct sched_param param = { .sched_priority = priority };
    pthread_setschedparam(pthread_self(), SCHED_RR, &param);
    pthread_setname_np(0, "http");
    pthread_t thread;
    pthread_create(&thread, NULL, sampler, NULL);

    int server = socket(AF_INET, SOCK_STREAM, 0);
    int yes = 1;
    setsockopt(server, SOL_SOCKET, SO_REUSEADDR, &yes, sizeof yes);
    struct sockaddr_in address = { .sin_family = AF_INET, .sin_port = htons((uint16_t)port),
                                   .sin_addr.s_addr = htonl(INADDR_ANY) };
    if (bind(server, (struct sockaddr *)&address, sizeof address) == -1 || listen(server, 8) == -1) {
        perror("qmora-status: listen");
        return 1;
    }
    printf("qmora-status: serving http://<target>:%d/status at priority %d\n", port, priority);
    fflush(stdout);
    for (;;) {
        int client = accept(server, NULL, NULL);
        if (client == -1) { if (errno == EINTR) continue; perror("qmora-status: accept"); return 1; }
        /* A client that stops reading must not block the server for everyone else. */
        struct timeval timeout = { 2, 0 };
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof timeout);
        setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof timeout);
        respond(client);
        close(client);
    }
}
