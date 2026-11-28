#ifndef MAC_TERMINAL_BRIDGE_H
#define MAC_TERMINAL_BRIDGE_H

#include <stdint.h>
#include <sys/types.h>

/// Starts a child with the slave as its controlling terminal. Only the parent returns.
pid_t appshare_open_pty(int *master, const char *path, char *const argv[], char *const envp[],
                       const char *directory, uint16_t columns, uint16_t rows);

int appshare_resize_pty(int master, uint16_t columns, uint16_t rows);

/// Stops and closes only the owned PTY session. The caller must reap the leader.
void appshare_end_pty(int master, pid_t leader);

#endif
