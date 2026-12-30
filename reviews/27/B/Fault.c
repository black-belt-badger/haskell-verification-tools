#include <stdio.h>
#include <stdlib.h>
#include <errno.h>
#include <signal.h>
#include <sys/types.h>
int __real_killpg(pid_t, int);
int __wrap_killpg(pid_t group, int sig) {
    if (sig == SIGKILL && getenv("FAIL_SIGNAL_TEST")) {
        fprintf(stderr, "inject EPERM for group %d\n", group);
        errno = EPERM;
        return -1;
    }
    return __real_killpg(group, sig);
}
