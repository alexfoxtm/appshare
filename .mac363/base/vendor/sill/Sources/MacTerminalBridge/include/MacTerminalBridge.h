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

// Local keeper transport. Descriptors are nonblocking and close-on-exec.
int appshare_terminal_connect(const char *path);
int appshare_terminal_process_lock(const char *directory, int require_system_parent);
// Hold only while the keeper owns the singleton. The returned directory fd anchors cleanup.
int appshare_terminal_pin_image(const char *directory, const char *executable, const char *info_plist);
void appshare_terminal_unpin_image(int image_directory);
int appshare_terminal_absent(const char *directory, const char *path);
int appshare_terminal_listen(const char *directory, const char *path, int *lock);
int appshare_terminal_accept(int listener);
int appshare_terminal_peer(int fd, void *token, unsigned int length);
int appshare_terminal_transfer(int fd, void *bytes, unsigned int length, int write, int timeout_ms);
int appshare_terminal_readable(int fd, int timeout_ms);
pid_t appshare_terminal_spawn(const char *executable);

#endif
