#define _GNU_SOURCE

#include <unistd.h>
#include <sys/syscall.h>
#include <sys/wait.h>
#include <sys/resource.h>
#include <spawn.h>
#include <stdio.h>
#include <errno.h>
#include <stdint.h>
#include <string.h>
#include <stdlib.h>
#include <time.h>
#include <fcntl.h>

#include <linux/spawn.h>

#define SYS_spawn 472

#define ALIGN8(x) (((x) + 7UL) & ~7UL)

#define CHILD_PATH "/bench_child"
#define OPEN_PATH  "/dev/null"

extern char **environ;

static int csv_mode = 0;

static void append_bytes(unsigned char *buf, size_t *off,
                         const void *src, size_t size)
{
    memcpy(buf + *off, src, size);
    *off += size;
}

static long nsec_diff(struct timespec a, struct timespec b)
{
    return (b.tv_sec - a.tv_sec) * 1000000000L +
           (b.tv_nsec - a.tv_nsec);
}

static long usec_from_timeval(struct timeval tv)
{
    return tv.tv_sec * 1000000L + tv.tv_usec;
}

static long rusage_user_us(const struct rusage *r)
{
    return usec_from_timeval(r->ru_utime);
}

static long rusage_sys_us(const struct rusage *r)
{
    return usec_from_timeval(r->ru_stime);
}

static int wait_child(pid_t pid)
{
    int status;
    pid_t r;

    do {
        r = waitpid(pid, &status, 0);
    } while (r < 0 && errno == EINTR);

    if (r < 0)
        return -errno;

    if (!WIFEXITED(status))
        return -ECHILD;

    if (WEXITSTATUS(status) != 0)
        return -EIO;

    return 0;
}

static void print_result_human(const char *method,
                               int round,
                               int iterations,
                               int fd_count,
                               struct timespec t0,
                               struct timespec t1,
                               struct rusage self0,
                               struct rusage self1,
                               struct rusage child0,
                               struct rusage child1)
{
    long wall_ns = nsec_diff(t0, t1);

    long parent_user_us =
        rusage_user_us(&self1) - rusage_user_us(&self0);
    long parent_sys_us =
        rusage_sys_us(&self1) - rusage_sys_us(&self0);

    long children_user_us =
        rusage_user_us(&child1) - rusage_user_us(&child0);
    long children_sys_us =
        rusage_sys_us(&child1) - rusage_sys_us(&child0);

    long total_cpu_us =
        parent_user_us + parent_sys_us +
        children_user_us + children_sys_us;

    printf("\n[%s]\n", method);
    printf("round:            %d\n", round);
    printf("iterations:       %d\n", iterations);
    printf("fd_count:         %d\n", fd_count);
    printf("total wall:       %.3f ms\n", wall_ns / 1000000.0);
    printf("avg wall:         %.3f us\n", wall_ns / 1000.0 / iterations);
    printf("parent user:      %.3f ms\n", parent_user_us / 1000.0);
    printf("parent sys:       %.3f ms\n", parent_sys_us / 1000.0);
    printf("children user:    %.3f ms\n", children_user_us / 1000.0);
    printf("children sys:     %.3f ms\n", children_sys_us / 1000.0);
    printf("total cpu:        %.3f ms\n", total_cpu_us / 1000.0);
    printf("avg cpu:          %.3f us\n", total_cpu_us / (double)iterations);
}

static void print_result_csv(const char *method,
                             int round,
                             int iterations,
                             int fd_count,
                             struct timespec t0,
                             struct timespec t1,
                             struct rusage self0,
                             struct rusage self1,
                             struct rusage child0,
                             struct rusage child1)
{
    long wall_ns = nsec_diff(t0, t1);

    long parent_user_us =
        rusage_user_us(&self1) - rusage_user_us(&self0);
    long parent_sys_us =
        rusage_sys_us(&self1) - rusage_sys_us(&self0);

    long children_user_us =
        rusage_user_us(&child1) - rusage_user_us(&child0);
    long children_sys_us =
        rusage_sys_us(&child1) - rusage_sys_us(&child0);

    long total_wall_us = wall_ns / 1000;
    long total_cpu_us =
        parent_user_us + parent_sys_us +
        children_user_us + children_sys_us;

    double avg_wall_us = total_wall_us / (double)iterations;
    double avg_cpu_us = total_cpu_us / (double)iterations;

    printf("%s,%d,%d,%d,%ld,%.3f,%ld,%ld,%ld,%ld,%ld,%.3f\n",
           method,
           round,
           iterations,
           fd_count,
           total_wall_us,
           avg_wall_us,
           parent_user_us,
           parent_sys_us,
           children_user_us,
           children_sys_us,
           total_cpu_us,
           avg_cpu_us);
}

static void print_result(const char *method,
                         int round,
                         int iterations,
                         int fd_count,
                         struct timespec t0,
                         struct timespec t1,
                         struct rusage self0,
                         struct rusage self1,
                         struct rusage child0,
                         struct rusage child1)
{
    if (!csv_mode) {
        print_result_human(method, round, iterations, fd_count,
                           t0, t1, self0, self1, child0, child1);
    }

    print_result_csv(method, round, iterations, fd_count,
                     t0, t1, self0, self1, child0, child1);
}

static unsigned char *build_spawn_payload(size_t *out_size, int fd_count)
{
    size_t cap;
    size_t off = 0;
    size_t entries_count;
    size_t entries_size;

    unsigned char *payload;
    struct spawn_args *hdr;

    struct spawn_attr *path_attr;
    struct spawn_attr *args_attr;
    struct spawn_attr *envp_attr;
    struct spawn_attr *fd_attr;

    size_t args_attr_off;
    size_t envp_attr_off;
    size_t fd_attr_off;

    entries_count = (size_t)fd_count + 3;
    entries_size = entries_count * sizeof(struct spawn_fd_entry);

    cap = 4096 + entries_size + sizeof(OPEN_PATH) + 512;
    cap = ALIGN8(cap);

    payload = aligned_alloc(8, cap);
    if (!payload) {
        perror("aligned_alloc");
        return NULL;
    }

    memset(payload, 0, cap);

    /*
     * [spawn_args]
     */
    hdr = (struct spawn_args *)(payload + off);
    hdr->version = SPAWN_ABI_VERSION;
    off += sizeof(*hdr);

    /*
     * PATH:
     * [spawn_attr][spawn_path_block][path]
     */
    off = ALIGN8(off);

    path_attr = (struct spawn_attr *)(payload + off);
    path_attr->type = SPAWN_ATTR_PATH;
    path_attr->next_attr_offset = 0;
    off += sizeof(*path_attr);

    {
        const char path[] = CHILD_PATH;
        struct spawn_path_block path_block = {
            .string_len = sizeof(path),
        };

        append_bytes(payload, &off, &path_block, sizeof(path_block));
        append_bytes(payload, &off, path, sizeof(path));
    }

    /*
     * ARGS:
     * argv = { CHILD_PATH, "bench" }
     */
    off = ALIGN8(off);
    args_attr_off = off;
    path_attr->next_attr_offset = args_attr_off;

    args_attr = (struct spawn_attr *)(payload + off);
    args_attr->type = SPAWN_ATTR_ARGS;
    args_attr->next_attr_offset = 0;
    off += sizeof(*args_attr);

    {
        const char arg0[] = CHILD_PATH;
        const char arg1[] = "bench";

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
     * inherit 0, 1, 2
     * open /dev/null into fd 3..fd_count+2
     */
    off = ALIGN8(off);
    fd_attr_off = off;
    envp_attr->next_attr_offset = fd_attr_off;

    fd_attr = (struct spawn_attr *)(payload + off);
    fd_attr->type = SPAWN_ATTR_FD;
    fd_attr->next_attr_offset = 0;
    off += sizeof(*fd_attr);

    {
        struct spawn_fd_block fd_block = {
            .count = entries_count,
            .size = entries_size + sizeof(OPEN_PATH),
        };

        append_bytes(payload, &off, &fd_block, sizeof(fd_block));

        /*
         * Explicitly inherit stdin/stdout/stderr.
         */
        for (int i = 0; i < 3; i++) {
            struct spawn_fd_entry e;

            memset(&e, 0, sizeof(e));
            e.dst_fd = i;
            e.entry_type = SPAWN_FD_INHERIT;
            e.src_fd = i;

            append_bytes(payload, &off, &e, sizeof(e));
        }

        /*
         * Open /dev/null into additional descriptors.
         */
        for (int i = 0; i < fd_count; i++) {
            struct spawn_fd_entry e;

            memset(&e, 0, sizeof(e));
            e.dst_fd = 3 + i;
            e.entry_type = SPAWN_FD_OPEN;
            e.path_off = 0;
            e.open_flags = O_RDONLY;
            e.mode = 0;

            append_bytes(payload, &off, &e, sizeof(e));
        }

        append_bytes(payload, &off, OPEN_PATH, sizeof(OPEN_PATH));
    }

    hdr->size = off;
    *out_size = off;

    return payload;
}

static int run_sys_spawn_once(struct spawn_args *payload)
{
    long pid;
    int ret;

    pid = syscall(SYS_spawn, payload);
    if (pid < 0)
        return -errno;

    ret = wait_child((pid_t)pid);
    if (ret)
        return ret;

    return 0;
}

static int bench_sys_spawn(int round, int iterations, int fd_count)
{
    unsigned char *payload;
    size_t payload_size;

    struct timespec t0, t1;
    struct rusage self0, self1;
    struct rusage child0, child1;

    int ret = 0;

    payload = build_spawn_payload(&payload_size, fd_count);
    if (!payload)
        return -ENOMEM;

    if (!csv_mode)
        printf("[bench] sys_spawn payload size = %zu bytes\n", payload_size);

    /*
     * Warmup outside measured region.
     */
    ret = run_sys_spawn_once((struct spawn_args *)payload);
    if (ret) {
        fprintf(stderr, "sys_spawn warmup failed: %s (%d)\n",
                strerror(-ret), ret);
        goto out;
    }

    getrusage(RUSAGE_SELF, &self0);
    getrusage(RUSAGE_CHILDREN, &child0);
    clock_gettime(CLOCK_MONOTONIC, &t0);

    for (int i = 0; i < iterations; i++) {
        ret = run_sys_spawn_once((struct spawn_args *)payload);
        if (ret) {
            fprintf(stderr, "sys_spawn iteration %d failed: %s (%d)\n",
                    i, strerror(-ret), ret);
            goto out;
        }
    }

    clock_gettime(CLOCK_MONOTONIC, &t1);
    getrusage(RUSAGE_SELF, &self1);
    getrusage(RUSAGE_CHILDREN, &child1);

    print_result("sys_spawn",
                 round,
                 iterations,
                 fd_count,
                 t0,
                 t1,
                 self0,
                 self1,
                 child0,
                 child1);

out:
    free(payload);
    return ret;
}

static int build_posix_actions(posix_spawn_file_actions_t *actions,
                               int fd_count)
{
    int ret;

    ret = posix_spawn_file_actions_init(actions);
    if (ret)
        return ret;

    /*
     * posix_spawn inherits 0, 1, 2 by default.
     * Add fd_count open actions matching sys_spawn OPEN entries.
     */
    for (int i = 0; i < fd_count; i++) {
        ret = posix_spawn_file_actions_addopen(actions,
                                               3 + i,
                                               OPEN_PATH,
                                               O_RDONLY,
                                               0);
        if (ret) {
            posix_spawn_file_actions_destroy(actions);
            return ret;
        }
    }

    return 0;
}

static int run_posix_spawn_once(posix_spawn_file_actions_t *actions)
{
    pid_t pid;
    int ret;

    char *argv[] = {
        (char *)CHILD_PATH,
        (char *)"bench",
        NULL,
    };

    char *envp[] = {
        (char *)"HOME=/tmp",
        (char *)"PATH=/bin",
        NULL,
    };

    ret = posix_spawn(&pid, CHILD_PATH, actions, NULL, argv, envp);
    if (ret)
        return -ret;

    ret = wait_child(pid);
    if (ret)
        return ret;

    return 0;
}

static int bench_posix_spawn(int round, int iterations, int fd_count)
{
    posix_spawn_file_actions_t actions;

    struct timespec t0, t1;
    struct rusage self0, self1;
    struct rusage child0, child1;

    int ret;

    ret = build_posix_actions(&actions, fd_count);
    if (ret) {
        fprintf(stderr, "posix_spawn_file_actions failed: %s (%d)\n",
                strerror(ret), ret);
        return -ret;
    }

    /*
     * Warmup outside measured region.
     */
    ret = run_posix_spawn_once(&actions);
    if (ret) {
        fprintf(stderr, "posix_spawn warmup failed: %s (%d)\n",
                strerror(-ret), ret);
        goto out;
    }

    getrusage(RUSAGE_SELF, &self0);
    getrusage(RUSAGE_CHILDREN, &child0);
    clock_gettime(CLOCK_MONOTONIC, &t0);

    for (int i = 0; i < iterations; i++) {
        ret = run_posix_spawn_once(&actions);
        if (ret) {
            fprintf(stderr, "posix_spawn iteration %d failed: %s (%d)\n",
                    i, strerror(-ret), ret);
            goto out;
        }
    }

    clock_gettime(CLOCK_MONOTONIC, &t1);
    getrusage(RUSAGE_SELF, &self1);
    getrusage(RUSAGE_CHILDREN, &child1);

    print_result("posix_spawn",
                 round,
                 iterations,
                 fd_count,
                 t0,
                 t1,
                 self0,
                 self1,
                 child0,
                 child1);

out:
    posix_spawn_file_actions_destroy(&actions);
    return ret;
}

static int bench_single(int iterations, int fd_count, const char *mode)
{
    int ret;

    if (!csv_mode) {
        printf("[bench] child      = %s\n", CHILD_PATH);
        printf("[bench] open path  = %s\n", OPEN_PATH);
        printf("[bench] iterations = %d\n", iterations);
        printf("[bench] fd_count   = %d\n", fd_count);
        printf("[bench] mode       = %s\n", mode);
    }

    if (!strcmp(mode, "both") || !strcmp(mode, "sys")) {
        ret = bench_sys_spawn(0, iterations, fd_count);
        if (ret)
            return ret;
    }

    if (!strcmp(mode, "both") || !strcmp(mode, "posix")) {
        ret = bench_posix_spawn(0, iterations, fd_count);
        if (ret)
            return ret;
    }

    if (strcmp(mode, "both") &&
        strcmp(mode, "sys") &&
        strcmp(mode, "posix")) {
        fprintf(stderr, "unknown mode: %s\n", mode);
        return -EINVAL;
    }

    return 0;
}

static void csv_header(void)
{
    printf("BENCH_CSV_BEGIN\n");
    printf("method,round,iterations,fd_count,total_wall_us,avg_wall_us,"
           "parent_user_us,parent_sys_us,children_user_us,children_sys_us,"
           "total_cpu_us,avg_cpu_us\n");
}

static void csv_footer(void)
{
    printf("BENCH_CSV_END\n");
}

static int run_suite(int iterations, int rounds)
{
    /*
     * Enough points for a nice graph.
     *
     * Keep upper values reasonable for QEMU/initramfs testing.
     * If it runs too slowly, reduce iterations or remove 768/1024.
     */
    int fd_counts[] = {
        0,
        1,
        2,
        4,
        8,
        16,
        32,
        48,
        64,
        96,
        128,
        192,
        256,
        384,
        512,
        768
    };

    size_t n = sizeof(fd_counts) / sizeof(fd_counts[0]);
    int ret;

    csv_mode = 1;

    csv_header();

    for (int round = 0; round < rounds; round++) {
        for (size_t i = 0; i < n; i++) {
            int fd_count = fd_counts[i];

            ret = bench_sys_spawn(round, iterations, fd_count);
            if (ret) {
                fprintf(stderr,
                        "suite failed: method=sys_spawn round=%d fd_count=%d ret=%d\n",
                        round, fd_count, ret);
                csv_footer();
                return ret;
            }

            fflush(stdout);

            ret = bench_posix_spawn(round, iterations, fd_count);
            if (ret) {
                fprintf(stderr,
                        "suite failed: method=posix_spawn round=%d fd_count=%d ret=%d\n",
                        round, fd_count, ret);
                csv_footer();
                return ret;
            }

            fflush(stdout);
        }
    }

    csv_footer();

    return 0;
}

static void usage(const char *prog)
{
    fprintf(stderr,
            "usage:\n"
            "  %s suite [iterations] [rounds]\n"
            "  %s [iterations] [fd_count] [both|sys|posix] [csv]\n"
            "\n"
            "examples:\n"
            "  %s suite\n"
            "  %s suite 50 5\n"
            "  %s 100 64 both\n"
            "  %s 100 256 sys csv\n",
            prog, prog, prog, prog, prog, prog);
}

int main(int argc, char **argv)
{
    int iterations = 100;
    int fd_count = 64;
    int rounds = 5;
    const char *mode = "both";
    int ret;

    if (argc >= 2 && !strcmp(argv[1], "suite")) {
        if (argc >= 3)
            iterations = atoi(argv[2]);

        if (argc >= 4)
            rounds = atoi(argv[3]);

        if (iterations <= 0 || rounds <= 0) {
            usage(argv[0]);
            return 1;
        }

        ret = run_suite(iterations, rounds);
        return ret ? 1 : 0;
    }

    if (argc >= 2)
        iterations = atoi(argv[1]);

    if (argc >= 3)
        fd_count = atoi(argv[2]);

    if (argc >= 4)
        mode = argv[3];

    if (argc >= 5 && !strcmp(argv[4], "csv"))
        csv_mode = 1;

    if (iterations <= 0 || fd_count < 0) {
        usage(argv[0]);
        return 1;
    }

    if (csv_mode)
        csv_header();

    ret = bench_single(iterations, fd_count, mode);

    if (csv_mode)
        csv_footer();

    return ret ? 1 : 0;
}
