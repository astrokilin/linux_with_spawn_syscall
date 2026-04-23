#include <unistd.h>
#include <sys/syscall.h>
#include <stdio.h>
#include <errno.h>

#define SYS_spawn 472

int main() {
    const char *msg = "Hello from sys_spawn!";

    long ret = syscall(SYS_spawn, msg);

    if (ret < 0) {
        perror("sys_spawn failed");
        printf("errno = %d\n", errno);
        return 1;
    }

    printf("sys_spawn returned: %ld\n", ret);

    return 0;
}
