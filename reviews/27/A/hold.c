#define _GNU_SOURCE
#include <stdio.h>
#include <fcntl.h>
#include <unistd.h>
int main(void) {
  printf("%d\n",fcntl(0,F_GETPIPE_SZ)); fflush(stdout);
  usleep(1700000);
  return 0;
}
