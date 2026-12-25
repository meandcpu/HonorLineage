#define _GNU_SOURCE
#include <errno.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/syscall.h>
#include <unistd.h>

#define KSU_INSTALL_MAGIC1 0xDEADBEEF
#define SUSFS_MAGIC        0xFAFAFAFA
#define CMD_SUSFS_HIDE_SUS_MNTS_FOR_NON_SU_PROCS 0x55561U

struct st_susfs_hide_sus_mnts_for_non_su_procs {
    bool enabled;
    int err;
};

_Static_assert(sizeof(struct st_susfs_hide_sus_mnts_for_non_su_procs) == 8, "abi size");
_Static_assert(offsetof(struct st_susfs_hide_sus_mnts_for_non_su_procs, err) == 4, "abi offset");

int main(int argc, char **argv) {
    if (argc != 2 || (strcmp(argv[1], "0") != 0 && strcmp(argv[1], "1") != 0)) {
        fprintf(stderr, "usage: susfs_ctl <0|1>\n");
        return 2;
    }
    if (access("/proc/susfs_hide_mounts", F_OK) != 0) {
        fprintf(stderr, "susfs_ctl: /proc/susfs_hide_mounts absent (LKM not loaded)\n");
        return 3;
    }
    struct st_susfs_hide_sus_mnts_for_non_su_procs info;
    memset(&info, 0, sizeof(info));
    info.enabled = (argv[1][0] == '1');
    info.err = -1;
    long rc = syscall(SYS_reboot, (int)KSU_INSTALL_MAGIC1, (int)SUSFS_MAGIC,
                      CMD_SUSFS_HIDE_SUS_MNTS_FOR_NON_SU_PROCS, &info);
    if (rc != 0 || info.err != 0) {
        fprintf(stderr, "susfs_ctl: supercall failed rc=%ld errno=%d err=%d\n",
                rc, errno, info.err);
        return 1;
    }
    return 0;
}
