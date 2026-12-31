/*
 * honorlineage zygote_exec — static aarch64 launcher for guest Android 16/17 zygote64 and zygote_next.
 *
 * Stands in for init inside the pivoted guest mount namespace:
 *   - Creates /dev/socket/zygote (fd 3) and /dev/socket/usap_pool_primary (fd 4)
 *   - Exports ANDROID_SOCKET_zygote=3, ANDROID_SOCKET_usap_pool_primary=4
 *   - Inherits BOOTCLASSPATH / SYSTEMSERVERCLASSPATH / etc. computed by inner.sh
 *   - Redirects stdio to /dev/null and closes fds >= 5
 *   - execve("/system/bin/app_process64", ...)
 */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/ptrace.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <sys/xattr.h>
#include <time.h>
#include <unistd.h>

#define AID_SYSTEM 1000
#define AEEIOCTL_RT_MON_KICK 0x8004700aUL

static void make_socket(const char *path, int target_fd) {
    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;

    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) {
        perror("socket");
        exit(1);
    }
    if (fd != target_fd) {
        if (dup3(fd, target_fd, 0) < 0) {
            perror("dup3");
            exit(1);
        }
        close(fd);
    }
    unlink(path);
    strncpy(addr.sun_path, path, sizeof(addr.sun_path) - 1);
    if (bind(target_fd, (struct sockaddr *)&addr, sizeof(addr)) < 0) {
        perror(path);
        exit(1);
    }
    if (listen(target_fd, 10) < 0) {
        perror("listen");
        exit(1);
    }
    chmod(path, 0660);
    chown(path, 0, AID_SYSTEM);
}

static void make_seqpacket_socket(const char *path, int target_fd, const char *secontext) {
    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;

    int fd = socket(AF_UNIX, SOCK_SEQPACKET, 0);
    if (fd < 0) {
        perror("socket(seqpacket)");
        exit(1);
    }
    if (fd != target_fd) {
        if (dup3(fd, target_fd, 0) < 0) {
            perror("dup3(seqpacket)");
            exit(1);
        }
        close(fd);
    }
    unlink(path);
    strncpy(addr.sun_path, path, sizeof(addr.sun_path) - 1);
    if (bind(target_fd, (struct sockaddr *)&addr, sizeof(addr)) < 0) {
        perror(path);
        exit(1);
    }
    if (listen(target_fd, 10) < 0) {
        perror("listen(seqpacket)");
        exit(1);
    }
    chmod(path, 0660);
    chown(path, 0, AID_SYSTEM);
    if (secontext && *secontext) {
        if (setxattr(path, "security.selinux", secontext, strlen(secontext) + 1, 0) < 0) {
            perror("setxattr(security.selinux)");
        }
    }
}

static const char *const kEnvSpec[][2] = {
    {"PATH", "/system/bin:/system/xbin"},
    {"ANDROID_ROOT", "/system"},
    {"ANDROID_DATA", "/data"},
    {"ANDROID_STORAGE", "/storage"},
    {"ANDROID_ART_ROOT", "/apex/com.android.art"},
    {"ANDROID_I18N_ROOT", "/apex/com.android.i18n"},
    {"ANDROID_TZDATA_ROOT", "/apex/com.android.tzdata"},
    {"BOOTCLASSPATH", NULL},
    {"DEX2OATBOOTCLASSPATH", NULL},
    {"SYSTEMSERVERCLASSPATH", NULL},
    {"STANDALONE_SYSTEMSERVER_JARS", NULL},
    {"EXTERNAL_STORAGE", "/sdcard"},
    {"ASEC_MOUNTPOINT", "/mnt/asec"},
    {"ANDROID_ASSETS", "/system/app"},
};

int main(int argc, char **argv_in) {
    static char *envp[32];
    int n = 0;

    if (argc > 1 && strcmp(argv_in[1], "--kick-rt-monitor") == 0) {
        long secs = 150;
        if (argc > 2) {
            char *end = NULL;
            long v = strtol(argv_in[2], &end, 10);
            if (end && *end == '\0' && v >= 30 && v <= 600) secs = v;
        }
        int fd = open("/dev/RT_Monitor", O_RDONLY);
        if (fd < 0) {
            perror("open(/dev/RT_Monitor)");
            return 1;
        }
        int rc = ioctl(fd, AEEIOCTL_RT_MON_KICK, (unsigned long)secs);
        int saved = errno;
        close(fd);
        if (rc != 0) {
            errno = saved;
            perror("ioctl(AEEIOCTL_RT_MON_KICK)");
            return 1;
        }
        return 0;
    }

    if (argc > 1 && strcmp(argv_in[1], "--zygote-next") == 0) {
        setpgid(0, 0);
        make_seqpacket_socket("/dev/socket/zygote_next", 3, "u:object_r:zygote_next_socket:s0");
        envp[n++] = "ANDROID_SOCKET_zygote_next=3";
        for (size_t i = 0; i < sizeof(kEnvSpec) / sizeof(kEnvSpec[0]); i++) {
            const char *name = kEnvSpec[i][0];
            const char *val = getenv(name);
            if (!val || !*val) val = kEnvSpec[i][1];
            if (!val) continue;
            size_t len = strlen(name) + strlen(val) + 2;
            char *entry = (char *)malloc(len);
            if (!entry) exit(2);
            snprintf(entry, len, "%s=%s", name, val);
            envp[n++] = entry;
        }
        envp[n] = NULL;

        int null_fd = open("/dev/null", O_RDWR);
        if (null_fd >= 0) {
            dup3(null_fd, 0, 0);
            dup3(null_fd, 1, 0);
            dup3(null_fd, 2, 0);
            if (null_fd > 3) close(null_fd);
        }
        for (int fd = 4; fd < 1024; fd++) close(fd);

        char *zn_argv[] = {
            "zygote_next",
            "--name", "zygote_next",
            "--species", "android-native-app",
            "--log-level", "INFO",
            "--arg-buf-padding", "xxxxxxxxxxxxxxxxxxxxxxxxxxxxxx",
            NULL
        };
        execve("/system/bin/zygote_next", zn_argv, envp);
        return 127;
    }

    setpgid(0, 0);
    make_socket("/dev/socket/zygote", 3);
    make_socket("/dev/socket/usap_pool_primary", 4);

    envp[n++] = "ANDROID_SOCKET_zygote=3";
    envp[n++] = "ANDROID_SOCKET_usap_pool_primary=4";

    for (size_t i = 0; i < sizeof(kEnvSpec) / sizeof(kEnvSpec[0]); i++) {
        const char *name = kEnvSpec[i][0];
        const char *val = getenv(name);
        if (!val || !*val) val = kEnvSpec[i][1];
        if (!val) {
            fprintf(stderr, "[zygote_exec] WARN: %s unset\n", name);
            continue;
        }
        size_t len = strlen(name) + strlen(val) + 2;
        char *entry = (char *)malloc(len);
        if (!entry) exit(2);
        snprintf(entry, len, "%s=%s", name, val);
        envp[n++] = entry;
    }
    envp[n] = NULL;

    const char *jit = getenv("HL_FORCE_JIT_ZYGOTE");
    int force_jit = (jit && strcmp(jit, "1") == 0);
    const char *ptrace_bin = getenv("HL_ZYGISK_PTRACE");
    int use_ptrace = (ptrace_bin && *ptrace_bin && access(ptrace_bin, X_OK) == 0);
    fprintf(stderr, "[zygote_exec] launching app_process64 (force_jit=%d, ptrace=%d)\n",
            force_jit, use_ptrace);

    char *argv[10];
    int a = 0;
    argv[a++] = "zygote64";
    argv[a++] = "-Xzygote";
    if (force_jit) argv[a++] = "-Xforcejitzygote";
    argv[a++] = "/system/bin";
    argv[a++] = "--zygote";
    argv[a++] = "--start-system-server";
    argv[a++] = "--socket-name=zygote";
    argv[a] = NULL;

    if (!use_ptrace) {
        int null_fd = open("/dev/null", O_RDWR);
        if (null_fd >= 0) {
            dup3(null_fd, 0, 0);
            dup3(null_fd, 1, 0);
            dup3(null_fd, 2, 0);
            if (null_fd > 4) close(null_fd);
        }
        for (int fd = 5; fd < 1024; fd++) close(fd);

        execve("/system/bin/app_process64", argv, envp);
        return 127;
    }

    pid_t child = fork();
    if (child < 0) {
        perror("fork");
        return 1;
    }
    if (child == 0) {
        int null_fd = open("/dev/null", O_RDWR);
        if (null_fd >= 0) {
            dup3(null_fd, 0, 0);
            dup3(null_fd, 1, 0);
            dup3(null_fd, 2, 0);
            if (null_fd > 4) close(null_fd);
        }
        for (int fd = 5; fd < 1024; fd++) close(fd);
        if (ptrace(PTRACE_TRACEME, 0, 0, 0) < 0) {
            _exit(126);
        }
        raise(SIGSTOP);
        execve("/system/bin/app_process64", argv, envp);
        _exit(127);
    }

    /* Parent: child owns zygote/usap sockets; wait for pre-exec SIGSTOP -> PTRACE_EVENT_EXEC */
    close(3);
    close(4);

    int st = 0;
    while (waitpid(child, &st, __WALL) < 0) {
        if (errno != EINTR) {
            kill(child, SIGCONT);
            goto wait_child;
        }
    }
    if (!WIFSTOPPED(st)) {
        goto wait_child;
    }

    if (ptrace(PTRACE_SETOPTIONS, child, 0, PTRACE_O_TRACEEXEC) < 0) {
        perror("PTRACE_SETOPTIONS");
        ptrace(PTRACE_DETACH, child, 0, 0);
        goto wait_child;
    }
    if (ptrace(PTRACE_CONT, child, 0, 0) < 0) {
        perror("PTRACE_CONT");
        ptrace(PTRACE_DETACH, child, 0, 0);
        goto wait_child;
    }

    int got_exec = 0;
    for (;;) {
        pid_t w;
        while ((w = waitpid(child, &st, __WALL)) < 0 && errno == EINTR) {
        }
        if (w < 0) {
            perror("waitpid(exec)");
            break;
        }
        if (WIFEXITED(st) || WIFSIGNALED(st)) {
            goto wait_child;
        }
        if (!WIFSTOPPED(st)) {
            break;
        }
        if ((st >> 16) == PTRACE_EVENT_EXEC) {
            got_exec = 1;
            break;
        }
        int sig = ((st >> 16) == 0) ? WSTOPSIG(st) : 0;
        if (sig == SIGSTOP || sig == SIGTRAP) sig = 0;
        if (ptrace(PTRACE_CONT, child, 0, (void *)(long)sig) < 0) {
            ptrace(PTRACE_DETACH, child, 0, 0);
            goto wait_child;
        }
    }

    if (!got_exec) {
        ptrace(PTRACE_DETACH, child, 0, 0);
        goto wait_child;
    }

    /* Handoff matching NyaZygisk ptrace_bus.rs: halt via SIGSTOP, then PTRACE_DETACH(..., SIGSTOP) */
    kill(child, SIGSTOP);
    if (ptrace(PTRACE_CONT, child, 0, 0) < 0) {
        ptrace(PTRACE_DETACH, child, 0, SIGCONT);
        goto wait_child;
    }

    int halted = 0;
    for (;;) {
        pid_t w;
        while ((w = waitpid(child, &st, __WALL)) < 0 && errno == EINTR) {
        }
        if (w < 0) {
            perror("waitpid(stop)");
            break;
        }
        if (WIFEXITED(st) || WIFSIGNALED(st)) {
            goto wait_child;
        }
        if (!WIFSTOPPED(st)) {
            break;
        }
        if (WSTOPSIG(st) == SIGSTOP && (st >> 16) == 0) {
            halted = 1;
            break;
        }
        int sig = ((st >> 16) == 0) ? WSTOPSIG(st) : 0;
        if (sig == SIGSTOP || sig == SIGTRAP) sig = 0;
        if (ptrace(PTRACE_CONT, child, 0, (void *)(long)sig) < 0) {
            ptrace(PTRACE_DETACH, child, 0, SIGCONT);
            goto wait_child;
        }
    }

    if (!halted || ptrace(PTRACE_DETACH, child, 0, (void *)(long)SIGSTOP) < 0) {
        perror("PTRACE_DETACH(SIGSTOP)");
        ptrace(PTRACE_DETACH, child, 0, SIGCONT);
        kill(child, SIGCONT);
        goto wait_child;
    }

    pid_t tracer = fork();
    if (tracer == 0) {
        int log_fd = open("/data/nyazygisk_trace.log", O_WRONLY | O_CREAT | O_TRUNC, 0644);
        if (log_fd >= 0) {
            dup2(log_fd, STDOUT_FILENO);
            dup2(log_fd, STDERR_FILENO);
            if (log_fd > STDERR_FILENO) close(log_fd);
        }
        char pid_str[32];
        snprintf(pid_str, sizeof(pid_str), "%d", (int)child);
        setenv("TMP_PATH", "/data/system_de/0/.nz", 1);
        execl(ptrace_bin, ptrace_bin, "trace", pid_str, "--spawn", (char *)NULL);
        _exit(127);
    }

    int tracer_ok = 0;
    if (tracer > 0) {
        int tst = 0;
        int timed_out = 1;
        for (int i = 0; i < 1500; i++) {
            pid_t r = waitpid(tracer, &tst, WNOHANG);
            if (r == tracer) {
                timed_out = 0;
                break;
            }
            if (r < 0 && errno != EINTR) {
                timed_out = 0;
                break;
            }
            struct timespec ts = {0, 10000000L};
            nanosleep(&ts, NULL);
        }
        if (timed_out) {
            fprintf(stderr, "[zygote_exec] WARN: tracer timed out for pid %d; killing tracer\n", (int)child);
            kill(tracer, SIGKILL);
            while (waitpid(tracer, &tst, 0) < 0 && errno == EINTR) {}
        } else if (WIFEXITED(tst) && WEXITSTATUS(tst) == 0) {
            tracer_ok = 1;
        } else {
            fprintf(stderr, "[zygote_exec] WARN: tracer failed (status=0x%x); resuming uninjected\n", tst);
        }
    }
    if (!tracer_ok) {
        kill(child, SIGCONT);
    }

wait_child:
    while (waitpid(child, &st, 0) < 0 && errno == EINTR) {}
    if (WIFEXITED(st)) return WEXITSTATUS(st);
    return 1;
}
