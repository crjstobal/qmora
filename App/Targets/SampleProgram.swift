import Foundation

/// The program behind "Run Test Program": a small C file that proves the whole chain works
/// (qcc on the Mac, copy to the target, run on QNX) and prints things only QNX can answer.
enum SampleProgram {
    static let name = "hello-qnx"
    static let folder = Paths.support.appending(path: "samples/\(name)", directoryHint: .isDirectory)
    static let source = folder.appending(path: "hello.c")
    static let binary = folder.appending(path: name)

    static let code = #"""
        /* hello-qnx: the first program qMora builds and runs on a QNX 8.0 target. */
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
        """#

    static func write() throws {
        try Paths.ensure(folder)
        try Data(code.utf8).write(to: source)
    }
}
