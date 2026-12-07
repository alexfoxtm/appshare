#ifndef APPROVAL_XPC_H
#define APPROVAL_XPC_H

#include <stddef.h>
#include <stdint.h>

typedef void (*approval_sudo_fn)(uint64_t op, const uint8_t *frame, size_t length, int hosts, void *context,
                                 int *status, uint8_t *signature, size_t *signature_len);
typedef void (*approval_phone_fn)(const uint8_t *frame, size_t length, void *context);

void approval_xpc_serve(approval_sudo_fn on_sudo, approval_phone_fn on_phone, void *context);
void approval_host_start(approval_phone_fn on_frame, void *context);
void approval_host_send(const uint8_t *frame, size_t length);

#endif
