#include "MacTerminalBridge.h"

#include <libproc.h>
#include <signal.h>
#include <stdlib.h>
#include <sys/ioctl.h>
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
