#include "MacTerminalBridge.h"

#include <libproc.h>
#include <errno.h>
#include <fcntl.h>
#include <mach/message.h>
#include <poll.h>
#include <signal.h>
#include <spawn.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>
#include <util.h>

pid_t appshare_open_pty(int *master, const char *path, char *const argv[], char *const envp[],
                       const char *directory, uint16_t columns, uint16_t rows) {
    int descriptor_limit = getdtablesize();
    struct winsize size = { .ws_row = rows, .ws_col = columns };
    pid_t pid = forkpty(master, NULL, NULL, &size);
    if (pid == 0) {
        // The multithreaded host cannot run Swift or allocate memory here.
        for (int descriptor = STDERR_FILENO + 1; descriptor < descriptor_limit; ++descriptor) close(descriptor);
        struct sigaction action = { .sa_handler = SIG_DFL };
        sigemptyset(&action.sa_mask);
        for (int signo = 1; signo < NSIG; ++signo) {
            if (signo != SIGKILL && signo != SIGSTOP) sigaction(signo, &action, NULL);
        }
        sigset_t unblocked;
        sigemptyset(&unblocked);
        sigprocmask(SIG_SETMASK, &unblocked, NULL);
        if (chdir(directory) != 0) _exit(126);
        execve(path, argv, envp);
        _exit(127);
    }
    return pid;
}

int appshare_resize_pty(int master, uint16_t columns, uint16_t rows) {
    struct winsize size = { .ws_row = rows, .ws_col = columns };
    return ioctl(master, TIOCSWINSZ, &size);
}

void appshare_end_pty(int master, pid_t leader) {
    // The parent's unreaped child identifies the login session. Never signal a
    // process merely because it belongs to the same user or opened this TTY.
    if (leader > 1 && getsid(leader) == leader) {
        kill(leader, SIGSTOP);
        int bytes = proc_listpids(PROC_UID_ONLY, getuid(), NULL, 0);
        if (bytes > 0 && bytes <= 1024 * 1024) {
            int capacity = bytes + 4096;
            pid_t *pids = malloc((size_t)capacity);
            if (pids != NULL) {
                for (int pass = 0; pass < 2; ++pass) {
                    int count = proc_listpids(PROC_UID_ONLY, getuid(), pids, capacity) / (int)sizeof(pid_t);
                    for (int index = 0; index < count; ++index) {
                        pid_t candidate = pids[index];
                        if (candidate > 1 && candidate != leader && getsid(candidate) == leader) {
                            kill(candidate, SIGKILL);
                        }
                    }
                }
                free(pids);
            }
        }
    }
    close(master);
    if (leader > 1) kill(leader, SIGKILL);
}

static int local_address(struct sockaddr_un *address, const char *path) {
    size_t length = strlen(path);
    if (!length || length >= sizeof(address->sun_path)) return -1;
    memset(address, 0, sizeof(*address));
    address->sun_family = AF_UNIX;
    address->sun_len = (unsigned char)(offsetof(struct sockaddr_un, sun_path) + length + 1);
    memcpy(address->sun_path, path, length + 1);
    return 0;
}

static int configure_socket(int fd) {
    if (fd < 0) return -1;
    int one = 1;
    if (fcntl(fd, F_SETFD, FD_CLOEXEC) || fcntl(fd, F_SETFL, O_NONBLOCK) ||
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one))) {
        close(fd);
        return -1;
    }
    return fd;
}

int appshare_terminal_connect(const char *path) {
    struct sockaddr_un address;
    if (local_address(&address, path)) return -1;
    int fd = configure_socket(socket(AF_UNIX, SOCK_STREAM, 0));
    if (fd < 0) return -1;
    if (!connect(fd, (struct sockaddr *)&address, address.sun_len)) return fd;
    int error = errno;
    close(fd);
    errno = error;
    return -1;
}

static int terminal_system_parent(int fd) {
    int parent = openat(fd, "..", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (parent < 0) return 0;
    filesec_t security = filesec_init();
    struct stat info;
    int acl = 0;
    // Extended ACLs can grant create/delete rights separately from BSD write.
    int stable = security && !fstatx_np(parent, &info, security) && info.st_uid == 0 &&
        !(info.st_mode & 022) && !filesec_query_property(security, FILESEC_ACL, &acl) && !acl &&
        faccessat(parent, ".", W_OK, AT_EACCESS) == -1 && errno == EACCES;
    if (security) filesec_free(security);
    close(parent);
    return stable;
}

// Darwin's per-user runtime directory has a system-controlled parent. The
// socket and its owner-only lock file can be unlinked without dropping this gate.
int appshare_terminal_process_lock(const char *directory, int require_system_parent) {
    int fd = open(directory, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) return -1;
    struct stat info;
    if (fstat(fd, &info) || info.st_uid != geteuid()) goto fail;
    if (require_system_parent && !terminal_system_parent(fd)) goto fail;
    if (!flock(fd, LOCK_EX | LOCK_NB)) return fd;
fail:
    close(fd);
    return -1;
}

static int private_directory_at(int parent, const char *name) {
    if (mkdirat(parent, name, 0700) && errno != EEXIST) return -1;
    int fd = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) return -1;
    struct stat info;
    if (!fstat(fd, &info) && info.st_uid == geteuid() && (info.st_mode & 0777) == 0700) return fd;
    close(fd);
    return -1;
}

// A crashed keeper may leave its two names here. Touch only regular files in
// this private directory, without following links or modifying either source.
static int pin_file(int directory, const char *name, const char *source) {
    struct stat original, previous;
    if (lstat(source, &original) || !S_ISREG(original.st_mode)) return -1;
    if (fstatat(directory, name, &previous, AT_SYMLINK_NOFOLLOW) == 0) {
        if (!S_ISREG(previous.st_mode)) return -1;
        if (original.st_dev == previous.st_dev && original.st_ino == previous.st_ino) return 0;
        if (unlinkat(directory, name, 0)) return -1;
    } else if (errno != ENOENT) {
        return -1;
    }
    if (linkat(AT_FDCWD, source, directory, name, 0)) return -1;
    struct stat linked;
    if (!fstatat(directory, name, &linked, AT_SYMLINK_NOFOLLOW) &&
        linked.st_dev == original.st_dev && linked.st_ino == original.st_ino) return 0;
    unlinkat(directory, name, 0);
    return -1;
}

int appshare_terminal_pin_image(const char *directory, const char *executable, const char *info_plist) {
    int runtime = private_directory_at(AT_FDCWD, directory);
    if (runtime < 0) return -1;
    int image = private_directory_at(runtime, ".keeper-identity.app");
    close(runtime);
    if (image < 0) return -1;
    if (!pin_file(image, "Info.plist", info_plist)) {
        if (!pin_file(image, "AppShare", executable)) return image;
        unlinkat(image, "Info.plist", 0);
    }
    close(image);
    return -1;
}

void appshare_terminal_unpin_image(int image_directory) {
    if (image_directory < 0) return;
    unlinkat(image_directory, "AppShare", 0);
    unlinkat(image_directory, "Info.plist", 0);
    close(image_directory);
}

int appshare_terminal_absent(const char *directory, const char *path) {
    struct stat info;
    if (lstat(directory, &info)) return errno == ENOENT;
    if (!S_ISDIR(info.st_mode) || info.st_uid != geteuid() || (info.st_mode & 0777) != 0700) return 0;
    char name[sizeof(((struct sockaddr_un *)0)->sun_path)];
    int n = snprintf(name, sizeof(name), "%s/lock", directory);
    if (n < 0 || (size_t)n >= sizeof(name)) return 0;
    int gate = open(name, O_WRONLY | O_NOFOLLOW | O_CLOEXEC);
    if (gate < 0) return errno == ENOENT && lstat(path, &info) && errno == ENOENT;
    int absent = 0;
    if (!fstat(gate, &info) && S_ISREG(info.st_mode) && info.st_uid == geteuid() &&
        info.st_nlink == 1 && (info.st_mode & 0777) == 0600 && !flock(gate, LOCK_EX | LOCK_NB)) {
        absent = lstat(path, &info) ? errno == ENOENT : S_ISSOCK(info.st_mode) && info.st_uid == geteuid();
    }
    close(gate);
    return absent;
}

int appshare_terminal_listen(const char *directory, const char *path, int *lock) {
    struct sockaddr_un address;
    struct stat info;
    if (local_address(&address, path) || (mkdir(directory, 0700) && errno != EEXIST) ||
        lstat(directory, &info) || !S_ISDIR(info.st_mode) || info.st_uid != geteuid() ||
        (info.st_mode & 0777) != 0700) return -1;
    char name[sizeof(address.sun_path)];
    int n = snprintf(name, sizeof(name), "%s/lock", directory);
    if (n < 0 || (size_t)n >= sizeof(name)) return -1;
    int gate = open(name, O_WRONLY | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0600);
    if (gate < 0) return -1;
    if (fstat(gate, &info) || !S_ISREG(info.st_mode) || info.st_uid != geteuid() ||
        info.st_nlink != 1 || (info.st_mode & 0777) != 0600 || flock(gate, LOCK_EX | LOCK_NB)) {
        close(gate);
        return -1;
    }
    int fd = configure_socket(socket(AF_UNIX, SOCK_STREAM, 0));
    if (fd >= 0) {
        if (!lstat(path, &info) && (!S_ISSOCK(info.st_mode) || info.st_uid != geteuid())) goto fail;
        if (unlink(path) && errno != ENOENT) goto fail;
        if (!bind(fd, (struct sockaddr *)&address, address.sun_len) && !chmod(path, 0600) && !listen(fd, 4)) {
            *lock = gate;
            return fd;
        }
    }
fail:
    if (fd >= 0) close(fd);
    close(gate);
    return -1;
}

int appshare_terminal_accept(int listener) { return configure_socket(accept(listener, NULL, NULL)); }

int appshare_terminal_peer(int fd, void *token, unsigned int length) {
    uid_t uid;
    gid_t gid;
    socklen_t size = length;
    return length == sizeof(audit_token_t) && !getpeereid(fd, &uid, &gid) && uid == geteuid() &&
        !getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, token, &size) && size == length;
}

int appshare_terminal_readable(int fd, int timeout_ms) {
    struct pollfd item = {.fd = fd, .events = POLLIN};
    return poll(&item, 1, timeout_ms);
}

int appshare_terminal_transfer(int fd, void *buffer, unsigned int length, int writing, int timeout_ms) {
    char *bytes = buffer;
    uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    uint64_t deadline = now + (uint64_t)timeout_ms * 1000000;
    while (length && now < deadline) {
        struct pollfd item = {.fd = fd, .events = writing ? POLLOUT : POLLIN};
        int ready = poll(&item, 1, (int)((deadline - now + 999999) / 1000000));
        if (ready == 0 || (ready < 0 && errno != EINTR)) return 0;
        if (ready > 0) {
            ssize_t n = writing ? send(fd, bytes, length, 0) : recv(fd, bytes, length, 0);
            if (!n || (n < 0 && errno != EINTR && errno != EAGAIN)) return 0;
            if (n > 0) { bytes += n; length -= (unsigned int)n; }
        }
        now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    }
    return length == 0;
}

pid_t appshare_terminal_spawn(const char *executable) {
    posix_spawnattr_t attributes;
    posix_spawn_file_actions_t actions;
    if (posix_spawnattr_init(&attributes)) return -1;
    if (posix_spawn_file_actions_init(&actions)) {
        posix_spawnattr_destroy(&attributes);
        return -1;
    }
    int error = posix_spawnattr_setflags(&attributes, POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT);
    for (int fd = 0; fd < 3 && !error; ++fd)
        error = posix_spawn_file_actions_addopen(&actions, fd, "/dev/null", fd == 0 ? O_RDONLY : O_WRONLY, 0);
    char *const args[] = {(char *)executable, "--appshare-terminal-keeper", NULL};
    char *const environment[] = {"PATH=/usr/bin:/bin", NULL};
    pid_t pid = -1;
    if (!error) error = posix_spawn(&pid, executable, &actions, &attributes, args, environment);
    posix_spawn_file_actions_destroy(&actions);
    posix_spawnattr_destroy(&attributes);
    return error ? -1 : pid;
}
