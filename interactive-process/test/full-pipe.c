// Test executable only. Each concurrent case registers its own peer.
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdatomic.h>
#include <sys/wait.h>
#include <unistd.h>

int input_capacity(void) {
    return fcntl(STDIN_FILENO, F_GETPIPE_SZ);
}

static _Atomic pid_t denied[2];

void deny_stop(int buffered, pid_t pid) {
    denied[buffered] = pid;
}

int __real_killpg(pid_t, int);
int __wrap_killpg(pid_t group, int sig) {
    if (sig == SIGKILL && group > 0 && (group == denied[0] || group == denied[1])) {
        errno = EPERM;
        return -1;
    }
    return __real_killpg(group, sig);
}

// Observe without reaping. Distinguish a live peer from a zombie.
int peer_state(pid_t pid) {
    siginfo_t info = {0};
    int result;
    do {
        result = waitid(P_PID, pid, &info, WNOHANG | WNOWAIT | WEXITED);
    } while (result < 0 && errno == EINTR);
    if (result < 0) return errno == ECHILD ? -1 : -2;
    return info.si_pid ? 1 : 0;
}
