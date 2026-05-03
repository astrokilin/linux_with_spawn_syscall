#include <stdio.h>
#include <unistd.h>

int main(int argc, char **argv, char **envp)
{
    printf("[hello_child] Hello! I was launched by sys_spawn.\n");

    printf("[hello_child] argc = %d\n", argc);

    for (int i = 0; i < argc; i++) {
        printf("[hello_child] argv[%d] = %s\n", i, argv[i]);
    }

    if (envp && envp[0]) {
        printf("[hello_child] envp[0] = %s\n", envp[0]);
    }

    return 0;
}
