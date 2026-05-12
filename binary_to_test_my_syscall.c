#include <unistd.h>
#include <sys/syscall.h>
#include <stdio.h>
#include <errno.h>
#include <stdint.h>
#include <string.h>

#include <linux/spawn.h>

#define SYS_spawn 472

#define ALIGN8(x) (((x) + 7UL) & ~7UL)

static void append_bytes(unsigned char *buf, size_t *off,
                         const void *src, size_t size)
{
    memcpy(buf + *off, src, size);
    *off += size;
}

int main(void)
{
    unsigned char payload[4096] __attribute__((aligned(8)));
    size_t off = 0;

    struct spawn_args *hdr;

    struct spawn_attr *path_attr;
    struct spawn_attr *args_attr;
    struct spawn_attr *envp_attr;
    struct spawn_attr *fd_attr;

    size_t args_attr_off;
    size_t envp_attr_off;
    size_t fd_attr_off;

    long ret;

    memset(payload, 0, sizeof(payload));

    /*
     * [spawn_args]
     */
    hdr = (struct spawn_args *)(payload + off);
    hdr->version = SPAWN_ABI_VERSION;
    off += sizeof(*hdr);

    /*
     * PATH:
     * [spawn_attr][spawn_path]["/hello_child\0"]
     */
    off = ALIGN8(off);

    path_attr = (struct spawn_attr *)(payload + off);
    path_attr->type = SPAWN_ATTR_PATH;
    path_attr->next_attr_offset = 0;
    off += sizeof(*path_attr);

    {
        const char path[] = "/hello_child";
        struct spawn_path_block path_block = {
            .string_len = sizeof(path),
        };

        append_bytes(payload, &off, &path_block, sizeof(path_block));
        append_bytes(payload, &off, path, sizeof(path));
    }

    /*
     * ARGS:
     * argv = { "/hello_child", "spawn_test_arg" }
     *
     * [spawn_attr][spawn_args_block][u32 offsets[argc]][string table]
     */
    off = ALIGN8(off);
    args_attr_off = off;
    path_attr->next_attr_offset = args_attr_off;

    args_attr = (struct spawn_attr *)(payload + off);
    args_attr->type = SPAWN_ATTR_ARGS;
    args_attr->next_attr_offset = 0;
    off += sizeof(*args_attr);

    {
        const char arg0[] = "/hello_child";
        const char arg1[] = "spawn_test_arg";

        uint32_t offsets[2];

        struct spawn_args_block args_block = {
            .strtab_size = sizeof(arg0) + sizeof(arg1),
            .argc = 2,
        };

        offsets[0] = 0;
        offsets[1] = offsets[0] + sizeof(arg0);

        append_bytes(payload, &off, &args_block, sizeof(args_block));
        append_bytes(payload, &off, offsets, sizeof(offsets));

        append_bytes(payload, &off, arg0, sizeof(arg0));
        append_bytes(payload, &off, arg1, sizeof(arg1));
    }

    /*
     * ENVP:
     * envp = { "HOME=/tmp", "PATH=/bin" }
     *
     * [spawn_attr][spawn_env_block][u32 offsets[count]][string table]
     */
    off = ALIGN8(off);
    envp_attr_off = off;
    args_attr->next_attr_offset = envp_attr_off;

    envp_attr = (struct spawn_attr *)(payload + off);
    envp_attr->type = SPAWN_ATTR_ENVP;
    envp_attr->next_attr_offset = 0;
    off += sizeof(*envp_attr);

    {
        const char env0[] = "HOME=/tmp";
        const char env1[] = "PATH=/bin";

        uint32_t offsets[2];

        struct spawn_env_block env_block = {
            .count = 2,
            .strtab_size = sizeof(env0) + sizeof(env1),
        };

        offsets[0] = 0;
        offsets[1] = offsets[0] + sizeof(env0);

        append_bytes(payload, &off, &env_block, sizeof(env_block));
        append_bytes(payload, &off, offsets, sizeof(offsets));

        append_bytes(payload, &off, env0, sizeof(env0));
        append_bytes(payload, &off, env1, sizeof(env1));
    }

    /*
     * FD:
     * Inherit 0 as 0
     *
     * [spawn_attr][spawn_fd_block][spawn_fd_entry][empty string table]
     */
    off = ALIGN8(off);
    fd_attr_off = off;
    args_attr->next_attr_offset = fd_attr_off;

    fd_attr = (struct spawn_attr *)(payload + off);
    fd_attr->type = SPAWN_ATTR_FD;
    fd_attr->next_attr_offset = 0;
    off += sizeof(*fd_attr);

    {
        struct spawn_fd_entry fd_entry_0 = {
            .dst_fd = 0,
            .entry_type = SPAWN_FD_INHERIT,
            .src_fd = 0,
        };

        struct spawn_fd_entry fd_entry_1 = {
            .dst_fd = 1,
            .entry_type = SPAWN_FD_INHERIT,
            .src_fd = 1,
        };

        struct spawn_fd_entry fd_entry_2 = {
            .dst_fd = 2,
            .entry_type = SPAWN_FD_INHERIT,
            .src_fd = 2,
        };

        struct spawn_fd_block fd_block = {
            .count = 3,
            .size = sizeof(struct spawn_fd_entry) * 3,
        };

        append_bytes(payload, &off, &fd_block, sizeof(fd_block));
        append_bytes(payload, &off, &fd_entry_0, sizeof(fd_entry_0));
        append_bytes(payload, &off, &fd_entry_1, sizeof(fd_entry_1));
        append_bytes(payload, &off, &fd_entry_2, sizeof(fd_entry_2));
    }

    /*
     * Final payload size.
     */
    hdr->size = off;

    printf("[spawn_test] payload size = %llu\n",
           (unsigned long long)hdr->size);

    ret = syscall(SYS_spawn, hdr);

    if (ret < 0) {
        perror("[spawn_test] sys_spawn failed");
        printf("[spawn_test] errno = %d\n", errno);
        return 1;
    }

    printf("[spawn_test] sys_spawn returned pid = %ld\n", ret);

    return 0;
}
