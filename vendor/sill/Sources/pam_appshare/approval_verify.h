#ifndef APPROVAL_VERIFY_H
#define APPROVAL_VERIFY_H

#include <stddef.h>
#include <stdint.h>

int approval_verify_p256(const uint8_t *spki, size_t spki_len, const uint8_t *message, size_t message_len,
                         const uint8_t *signature, size_t signature_len);
/* A zero or unusable audit token never matches. */
int approval_peer_matches_token(const void *token, size_t token_len, const char *requirement);

#endif
