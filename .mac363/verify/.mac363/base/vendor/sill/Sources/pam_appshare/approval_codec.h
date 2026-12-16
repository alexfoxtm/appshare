#ifndef APPROVAL_CODEC_H
#define APPROVAL_CODEC_H

#include <stddef.h>
#include <stdint.h>

#define APPROVAL_HEADER_LEN 173
#define APPROVAL_ENROLL_LEN 131
#define APPROVAL_MAX_CHALLENGE 8192
#define APPROVAL_MAX_FRAME 12288
#define APPROVAL_MAX_TLV 512
#define APPROVAL_MAX_REQUESTED 8
#define APPROVAL_SPKI_LEN 91
#define APPROVAL_FP_LEN 32
#define APPROVAL_SIG_MAX 128

enum {
    APPROVAL_OUT_APPROVED = 0,
    APPROVAL_OUT_DECLINED = 1,
    APPROVAL_OUT_TIMEOUT = 2,
    APPROVAL_OUT_NO_APPROVER = 3,
    APPROVAL_OUT_LOCKED = 4,
    APPROVAL_OUT_ERROR = 5
};

typedef struct approval_challenge {
    uint8_t purpose;
    uint8_t mac_fp[32];
    uint8_t device_pin[32];
    uint8_t approval_fp[32];
    uint8_t nonce[32];
    uint64_t issued_at;
    uint64_t expires_at;
    uint32_t uid;
    uint32_t pid;
    uint8_t service[513];
    size_t service_len;
    uint8_t user[513];
    size_t user_len;
    uint8_t target_user[513];
    size_t target_len;
    uint8_t tty[513];
    size_t tty_len;
    uint8_t command[513];
    size_t command_len;
    uint8_t requested_by[8][513];
    size_t requested_len[8];
    int requested_count;
} approval_challenge;

typedef struct approval_path_fact {
    uint32_t uid;
    uint16_t mode;
    uint8_t kind; /* 0 missing, 1 directory, 2 file, 3 symlink */
} approval_path_fact;

typedef struct approval_facts {
    int parsed;
    int purpose;
    int service_is_sudo;
    uint64_t issued_at;
    uint64_t expires_at;
    uint64_t now;
    int nonce_match;
    int signature_ok;
    int posture_ok;
    int enrolled;
    int rate_ok;
    int outstanding;
} approval_facts;

const char *approval_module_path(void);
const char *approval_sudo_line(void);
const char *approval_daemon_requirement(void);
const char *approval_host_requirement(void);
const char *approval_sudo_requirement(void);

int approval_parse_approve(const uint8_t *bytes, size_t length, approval_challenge *out);
int approval_encode_approve(const approval_challenge *in, uint8_t *out, size_t cap, size_t *out_len);
int approval_parse_enroll(const uint8_t *bytes, size_t length, uint8_t mac[32], uint8_t pin[32], uint8_t nonce[32],
                          uint64_t *issued, uint64_t *expires);
int approval_parse_frame(const uint8_t *bytes, size_t length, uint8_t *op, uint8_t id[8]);
int approval_compare(const uint8_t *challenge, size_t challenge_len, const uint8_t *spki, size_t spki_len, char out[7]);
int approval_path_allows(const approval_path_fact *facts, int count);
int approval_sudo_insert(const char *text, char *out, size_t cap);
int approval_sudo_remove(const char *text, char *out, size_t cap);
int approval_forbidden_path(const char *path);
void approval_decide(const approval_facts *facts, int *verdict, int *outcome);
int approval_log_line(const uint8_t id[8], const char *purpose, int outcome, const char *device, uint64_t duration_ms,
                      char *out, size_t cap);
int approval_record_xml(uint32_t uid, const uint8_t mac[32], const uint8_t pin[32], const uint8_t spki[91],
                        const char *platform, const char *protection, uint64_t enrolled_at, const char *display_name,
                        char *out, size_t cap);
int approval_types_password(void);

#endif
