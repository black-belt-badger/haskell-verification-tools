// Test executable only. The sequential ordering probes suppress the actual
// stop and observe only their own short-lived child. Never reap in the probe.
#include <errno.h>
#include <signal.h>
#include <sys/wait.h>

static int observing, calls, state, deny_stop;
static pid_t leader;

static int child_state(pid_t pid) {
    siginfo_t info = {0};
    int r;
    do {
        r = waitid(P_PID, pid, &info, WEXITED | WNOHANG | WNOWAIT);
    } while (r < 0 && errno == EINTR);
    if (r < 0) return errno == ECHILD ? -1 : -2;
    return info.si_pid ? 1 : 0;
}

void observe_start(int deny) {
    calls = 0;
    leader = 0;
    deny_stop = deny;
    observing = 1;
}

int __real_killpg(pid_t, int);
int __wrap_killpg(pid_t group, int sig) {
    if (!observing || sig != SIGKILL) return __real_killpg(group, sig);
    ++calls;
    leader = group;
    state = child_state(group);
    if (deny_stop) {
        errno = EPERM;
        return -1;
    }
    return 0;
}

int observe_current(void) {
    return calls == 1 ? child_state(leader) : -3;
}

int observe_finish(void) {
    observing = 0;
    if (calls != 1) return -3;
    if (child_state(leader) != -1) return -4;
    return state;
}
