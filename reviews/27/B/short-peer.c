#define _GNU_SOURCE
#include <fcntl.h>
#include <stdio.h>
#include <unistd.h>
int main(void) {
    printf("%d %d\n", getpid(), fcntl(0,F_GETPIPE_SZ));
    fflush(stdout);
    usleep(6500000);
    return 0;
}
