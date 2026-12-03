/*
 * qmora-guard: tells QNX's High Availability Manager (ham) to keep qmora-sensor alive.
 *
 *   qmora-guard on  <path-to-qmora-sensor> [pid]
 *       ham restarts the sensor whenever it dies; with a pid it adopts the running one,
 *       without it ham starts the sensor itself
 *   qmora-guard off                          ham forgets it (the sensor keeps running, unguarded)
 *
 * The rule is the one in QNX's own HAM examples: an entity (the process), a condition
 * (CONDDEATH, it died) and an action (restart it), re-armed after every restart.
 * ham itself is watched by its Guardian process, so the watcher is watched too.
 */
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <ha/ham.h>

#define ENTITY "qmora-sensor"

int main(int argc, char **argv) {
    if (argc >= 2 && strcmp(argv[1], "off") == 0) {
        if (ham_connect(0) == -1) { perror("qmora-guard: ham_connect (is ham running?)"); return EXIT_FAILURE; }
        if (ham_detach_name(0, ENTITY, 0) == -1 && errno != ENOENT) { perror("qmora-guard: ham_detach_name"); return EXIT_FAILURE; }
        ham_disconnect(0);
        printf("qmora-guard: ham no longer watches %s\n", ENTITY);
        return EXIT_SUCCESS;
    }
    if (argc < 3 || strcmp(argv[1], "on") != 0) {
        fprintf(stderr, "usage: qmora-guard on <path-to-qmora-sensor> [pid] | qmora-guard off\n");
        return 2;
    }
    const char *path = argv[2];
    pid_t pid = argc >= 4 ? (pid_t)atoi(argv[3]) : -1;
    if (ham_connect(0) == -1) { perror("qmora-guard: ham_connect (is ham running?)"); return EXIT_FAILURE; }

    /* A pid: watch that running process. -1: ham starts the process itself from `path`. */
    ham_entity_t *entity = ham_attach(ENTITY, 0, pid > 0 ? pid : -1, path, 0);
    if (entity == NULL) { perror("qmora-guard: ham_attach"); return EXIT_FAILURE; }
    ham_condition_t *death = ham_condition(entity, CONDDEATH, "death", HREARMAFTERRESTART);
    if (death == NULL) { perror("qmora-guard: ham_condition"); return EXIT_FAILURE; }
    if (ham_action_restart(death, "restart", path, HREARMAFTERRESTART) == NULL) {
        perror("qmora-guard: ham_action_restart");
        return EXIT_FAILURE;
    }
    ham_disconnect(0);
    printf("qmora-guard: ham watches %s and restarts it when it dies\n", ENTITY);
    return EXIT_SUCCESS;
}
