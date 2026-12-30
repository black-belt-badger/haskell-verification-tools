#include <sys/wait.h>
#include <errno.h>
#include <signal.h>
#include <stdio.h>
#include <unistd.h>
#include <stdatomic.h>
static _Atomic int seen;
int observed(void) { return seen; }
int __real_killpg(pid_t,int);
int __wrap_killpg(pid_t pgid, int sig) {
    if(sig != SIGKILL) return __real_killpg(pgid, sig);
    siginfo_t info = {0};
    int r=waitid(P_PID, pgid, &info, WNOHANG|WEXITED|WNOWAIT);
    const char *state = (r < 0 && errno==ECHILD) ? "ECHILD" :
                          r < 0 ? "error" : info.si_pid ? "zombie" : "live";
    fprintf(stderr,"killpg(%d) at %s; injecting EPERM\n",pgid,state);
    seen = pgid;
    errno = EPERM;
    return -1;
}
