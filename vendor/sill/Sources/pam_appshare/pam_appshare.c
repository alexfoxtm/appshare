#define PAM_SM_AUTH
#include <security/pam_modules.h>
#include <security/pam_appl.h>

#include "approval_codec.h"
#include "approval_verify.h"

#include <SystemConfiguration/SystemConfiguration.h>
#include <dispatch/dispatch.h>
#include <libproc.h>
#include <notify.h>
#include <pwd.h>
#include <CommonCrypto/CommonDigest.h>
#include <os/log.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <sys/sysctl.h>
#include <mach/message.h>
#include <time.h>
#include <xpc/xpc.h>

/* Exported by libxpc. The current SDK header no longer declares it. */
extern void xpc_connection_get_audit_token(xpc_connection_t connection, audit_token_t *token);

/* A non-success never grants sudo. This module does not type or supply the Mac password.
 * PAM_IGNORE lets the stock sudo stack continue; AppShare does not implement that prompt.
 */

static int screen_locked(void) {
    int token = 0;
    uint64_t state = 1;
    if (notify_register_check("com.apple.sessionagent.screenIsLocked", &token) != NOTIFY_STATUS_OK) return 1;
    int rc = notify_get_state(token, &state);
    notify_cancel(token);
    return rc != NOTIFY_STATUS_OK || state != 0;
}

static int console_uid(uid_t *uid) {
    uid_t gid = 0;
    CFStringRef name = SCDynamicStoreCopyConsoleUser(NULL, uid, &gid);
    if (name == NULL) return 0;
    CFRelease(name);
    return 1;
}

static void copy_text(uint8_t *dest, size_t *len, size_t cap, const char *text) {
    if (text == NULL) text = "-";
    size_t n = strlen(text);
    if (n > cap) n = cap;
    memcpy(dest, text, n);
    *len = n;
}

static void command_line(uint8_t *dest, size_t *len) {
    copy_text(dest, len, 128, "sudo");
    int mib[3] = { CTL_KERN, KERN_PROCARGS2, getpid() };
    size_t size = 0;
    if (sysctl(mib, 3, NULL, &size, NULL, 0) != 0 || size < sizeof(int) || size > 65536) return;
    uint8_t *buf = malloc(size);
    if (buf == NULL) return;
    if (sysctl(mib, 3, buf, &size, NULL, 0) != 0) { free(buf); return; }
    int argc = 0;
    memcpy(&argc, buf, sizeof argc);
    if (argc < 1 || argc > 64) { free(buf); return; }
    size_t i = sizeof(int);
    while (i < size && buf[i] != 0) i++;
    while (i < size && buf[i] == 0) i++;
    uint8_t joined[480];
    size_t used = 0;
    for (int arg = 0; arg < argc && i < size; arg++) {
        size_t start = i;
        while (i < size && buf[i] != 0) i++;
        size_t n = i - start;
        if (i < size) i++;
        if (used > 0 && used < sizeof joined) joined[used++] = ' ';
        if (n > sizeof joined - used) n = sizeof joined - used;
        memcpy(joined + used, buf + start, n);
        used += n;
    }
    free(buf);
    if (used == 0) return;
    size_t keep = used;
    while (keep > 0) {
        size_t w = 0;
        int fit = 1;
        for (size_t c = 0; c < keep; c++) {
            uint8_t b = joined[c];
            size_t add = (b == '\\') ? 2 : ((b < 0x20 || b == 0x7f) ? 4 : 1);
            if (w + add > 512) { fit = 0; break; }
            w += add;
        }
        if (fit) break;
        keep--;
    }
    if (keep == 0) return;
    memcpy(dest, joined, keep);
    *len = keep;
}

static void requested_by(approval_challenge *challenge) {
    pid_t pid = getppid();
    for (int n = 0; n < 8 && pid > 1; n++) {
        char path[PROC_PIDPATHINFO_MAXSIZE];
        if (proc_pidpath(pid, path, sizeof path) <= 0) break;
        const char *base = strrchr(path, '/');
        base = base ? base + 1 : path;
        copy_text(challenge->requested_by[challenge->requested_count],
                  &challenge->requested_len[challenge->requested_count], 64, base);
        challenge->requested_count++;
        struct proc_bsdinfo info;
        if (proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, sizeof info) != (int)sizeof info) break;
        if ((pid_t)info.pbi_ppid == pid) break;
        pid = (pid_t)info.pbi_ppid;
    }
}

static int b64_value(char c) {
    if (c >= 'A' && c <= 'Z') return c - 'A';
    if (c >= 'a' && c <= 'z') return c - 'a' + 26;
    if (c >= '0' && c <= '9') return c - '0' + 52;
    if (c == '+') return 62;
    if (c == '/') return 63;
    return -1;
}

static int b64_decode(const char *text, uint8_t *out, size_t cap, size_t *out_len) {
    size_t n = strlen(text);
    if (n == 0 || n % 4 != 0) return 0;
    size_t w = 0;
    for (size_t i = 0; i < n; i += 4) {
        int v[4];
        for (int k = 0; k < 4; k++) {
            if (text[i + k] == '=') v[k] = 0;
            else {
                v[k] = b64_value(text[i + k]);
                if (v[k] < 0) return 0;
            }
        }
        if (w >= cap) return 0;
        out[w++] = (uint8_t)((v[0] << 2) | (v[1] >> 4));
        if (text[i + 2] != '=' && w < cap) out[w++] = (uint8_t)((v[1] << 4) | (v[2] >> 2));
        if (text[i + 3] != '=' && w < cap) out[w++] = (uint8_t)((v[2] << 6) | v[3]);
    }
    *out_len = w;
    return 1;
}

static int record_spki(uid_t uid, uint8_t spki[91], uint8_t pin[32], uint8_t mac[32]) {
    char path[256];
    snprintf(path, sizeof path, "/Library/Application Support/AppShare/Approvers/%u.plist", (unsigned)uid);
    FILE *file = fopen(path, "r");
    if (file == NULL) return 0;
    char buf[8192];
    size_t n = fread(buf, 1, sizeof buf - 1, file);
    fclose(file);
    if (n == 0 || n == sizeof buf - 1) return 0;
    buf[n] = 0;
    const char *keys[] = {"approvalSPKI", "devicePin", "macFingerprint"};
    size_t wants[] = {91, 32, 32};
    uint8_t *dests[] = {spki, pin, mac};
    for (int i = 0; i < 3; i++) {
        char marker[64];
        snprintf(marker, sizeof marker, "<key>%s</key>\n<data>", keys[i]);
        char *at = strstr(buf, marker);
        if (at == NULL) return 0;
        at += strlen(marker);
        char *end = strstr(at, "</data>");
        if (end == NULL || end - at > 200) return 0;
        char b64[201];
        memcpy(b64, at, (size_t)(end - at));
        b64[end - at] = 0;
        size_t got = 0;
        if (!b64_decode(b64, dests[i], wants[i], &got) || got != wants[i]) return 0;
    }
    return 1;
}

/* The reply block and the caller share this until both have finished. The buffer is not on the stack. */
struct approval_xpc_state {
    pthread_mutex_t lock;
    dispatch_semaphore_t sem;
    int caller_done;
    int reply_done;
    int got;
    int st;
    size_t n;
    uint8_t buffer[128];
};

static void approval_xpc_state_free(struct approval_xpc_state *state) {
    if (state == NULL) return;
    if (state->sem != NULL) dispatch_release(state->sem);
    pthread_mutex_destroy(&state->lock);
    free(state);
}

static struct approval_xpc_state *approval_xpc_state_new(void) {
    struct approval_xpc_state *state = calloc(1, sizeof *state);
    if (state == NULL) return NULL;
    if (pthread_mutex_init(&state->lock, NULL) != 0) {
        free(state);
        return NULL;
    }
    state->sem = dispatch_semaphore_create(0);
    if (state->sem == NULL) {
        pthread_mutex_destroy(&state->lock);
        free(state);
        return NULL;
    }
    return state;
}

static int xpc_call(uint64_t op, const uint8_t *frame, size_t frame_len, int *status, uint8_t *reply, size_t *reply_len,
                    int64_t wait_ns) {
    struct approval_xpc_state *state = approval_xpc_state_new();
    if (state == NULL) return 0;
    xpc_connection_t conn = xpc_connection_create_mach_service("dev.appshare.mac.approval", NULL, 0);
    if (conn == NULL) {
        approval_xpc_state_free(state);
        return 0;
    }
    xpc_connection_set_event_handler(conn, ^(xpc_object_t event) { (void)event; });
    if (xpc_connection_set_peer_code_signing_requirement(conn, approval_daemon_requirement()) != 0) {
        xpc_connection_cancel(conn);
        xpc_release(conn);
        approval_xpc_state_free(state);
        return 0;
    }
    xpc_connection_resume(conn);
    xpc_object_t msg = xpc_dictionary_create(NULL, NULL, 0);
    xpc_dictionary_set_uint64(msg, "op", op);
    xpc_dictionary_set_data(msg, "frame", frame, frame_len);
    xpc_connection_send_message_with_reply(conn, msg, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^(xpc_object_t event) {
        pthread_mutex_lock(&state->lock);
        if (!state->caller_done && xpc_get_type(event) == XPC_TYPE_DICTIONARY) {
            state->st = (int)xpc_dictionary_get_uint64(event, "status");
            size_t len = 0;
            const void *bytes = xpc_dictionary_get_data(event, "frame", &len);
            if (bytes != NULL && len <= sizeof state->buffer) {
                memcpy(state->buffer, bytes, len);
                state->n = len;
            }
            state->got = 1;
        }
        state->reply_done = 1;
        dispatch_semaphore_signal(state->sem);
        int free_now = state->caller_done;
        pthread_mutex_unlock(&state->lock);
        if (free_now) approval_xpc_state_free(state);
    });
    int timed = dispatch_semaphore_wait(state->sem, dispatch_time(DISPATCH_TIME_NOW, wait_ns)) != 0;
    int st = 0;
    size_t n = 0;
    uint8_t local[128];
    int got = 0;
    pthread_mutex_lock(&state->lock);
    if (!timed && state->got) {
        st = state->st;
        n = state->n;
        if (n > sizeof local) n = 0;
        if (n > 0) memcpy(local, state->buffer, n);
        got = 1;
    }
    state->caller_done = 1;
    int free_now = state->reply_done;
    pthread_mutex_unlock(&state->lock);
    if (free_now) approval_xpc_state_free(state);
    audit_token_t token;
    memset(&token, 0, sizeof token);
    xpc_connection_get_audit_token(conn, &token);
    int peer = approval_peer_matches_token(&token, sizeof token, approval_daemon_requirement());
    xpc_release(msg);
    xpc_connection_cancel(conn);
    xpc_release(conn);
    if (timed || !got || !peer) return 0;
    *status = st;
    if (reply && reply_len && n > 0 && n <= *reply_len) {
        memcpy(reply, local, n);
        *reply_len = n;
    } else if (reply_len) {
        *reply_len = 0;
    }
    return 1;
}

static void log_outcome(const uint8_t id[8], int outcome, uint64_t started) {
    char line[160];
    uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000000ull;
    uint64_t duration = now >= started ? now - started : 0;
    if (!approval_log_line(id, "sudo", outcome, "-", duration, line, sizeof line)) return;
    os_log(OS_LOG_DEFAULT, "%{private}s", line);
}

static int finish(int outcome, const uint8_t id[8], uint64_t started, int allow) {
    log_outcome(id, outcome, started);
    return allow ? PAM_SUCCESS : PAM_IGNORE;
}

PAM_EXTERN int pam_sm_authenticate(pam_handle_t *pamh, int flags, int argc, const char **argv) {
    (void)flags; (void)argc; (void)argv;
    if (pamh == NULL || approval_types_password()) return PAM_IGNORE;
    uint8_t id[8];
    arc4random_buf(id, sizeof id);
    uint64_t started = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000000ull;
    const char *service = NULL;
    if (pam_get_item(pamh, PAM_SERVICE, (const void **)&service) != PAM_SUCCESS || service == NULL || strcmp(service, "sudo") != 0) {
        return finish(APPROVAL_OUT_ERROR, id, started, 0);
    }
    const char *rhost = NULL;
    pam_get_item(pamh, PAM_RHOST, (const void **)&rhost);
    uid_t console = 0;
    int on_console = console_uid(&console);
    const char *ruser = NULL;
    pam_get_item(pamh, PAM_RUSER, (const void **)&ruser);
    struct passwd *pw = ruser ? getpwnam(ruser) : NULL;
    int posture = on_console && !screen_locked() && (rhost == NULL || rhost[0] == '\0') && pw && pw->pw_uid == console;
    if (!posture) return finish(APPROVAL_OUT_LOCKED, id, started, 0);
    uint8_t spki[91], pin[32], mac[32];
    if (!record_spki(console, spki, pin, mac)) return finish(APPROVAL_OUT_NO_APPROVER, id, started, 0);
    uint8_t digest[32];
    CC_SHA256(spki, 91, digest);
    approval_challenge challenge;
    memset(&challenge, 0, sizeof challenge);
    challenge.purpose = 1;
    memcpy(challenge.mac_fp, mac, 32);
    memcpy(challenge.device_pin, pin, 32);
    memcpy(challenge.approval_fp, digest, 32);
    arc4random_buf(challenge.nonce, 32);
    uint64_t now_ms = (uint64_t)(time(NULL) * 1000);
    challenge.issued_at = now_ms;
    challenge.expires_at = now_ms + 30000;
    challenge.uid = (uint32_t)console;
    challenge.pid = (uint32_t)getpid();
    copy_text(challenge.service, &challenge.service_len, 32, "sudo");
    copy_text(challenge.user, &challenge.user_len, 64, ruser);
    const char *target = NULL;
    pam_get_item(pamh, PAM_USER, (const void **)&target);
    copy_text(challenge.target_user, &challenge.target_len, 64, target);
    const char *tty = NULL;
    pam_get_item(pamh, PAM_TTY, (const void **)&tty);
    copy_text(challenge.tty, &challenge.tty_len, 64, tty);
    command_line(challenge.command, &challenge.command_len);
    requested_by(&challenge);
    uint8_t raw[APPROVAL_MAX_CHALLENGE];
    size_t raw_len = 0;
    if (!approval_encode_approve(&challenge, raw, sizeof raw, &raw_len)) return finish(APPROVAL_OUT_ERROR, id, started, 0);
    uint8_t frame[APPROVAL_MAX_FRAME];
    frame[0] = 1;
    memcpy(frame + 1, id, 8);
    memcpy(frame + 9, raw, raw_len);
    int status = 0;
    uint8_t reply[128];
    size_t reply_len = sizeof reply;
    if (!xpc_call(1, frame, 9 + raw_len, &status, reply, &reply_len, (int64_t)NSEC_PER_SEC)) {
        return finish(APPROVAL_OUT_NO_APPROVER, id, started, 0);
    }
    if (status != 2) {
        int outcome = status == 1 ? APPROVAL_OUT_NO_APPROVER : APPROVAL_OUT_ERROR;
        return finish(outcome, id, started, 0);
    }
    reply_len = sizeof reply;
    if (!xpc_call(2, id, 8, &status, reply, &reply_len, 30 * (int64_t)NSEC_PER_SEC)) {
        return finish(APPROVAL_OUT_TIMEOUT, id, started, 0);
    }
    if (status == 3) return finish(APPROVAL_OUT_DECLINED, id, started, 0);
    if (status == 4) return finish(APPROVAL_OUT_TIMEOUT, id, started, 0);
    if (status != 5 || reply_len == 0) return finish(APPROVAL_OUT_ERROR, id, started, 0);
    approval_facts facts = {
        .parsed = 1, .purpose = 1, .service_is_sudo = 1, .issued_at = challenge.issued_at,
        .expires_at = challenge.expires_at, .now = (uint64_t)(time(NULL) * 1000), .nonce_match = 1,
        .signature_ok = approval_verify_p256(spki, 91, raw, raw_len, reply, reply_len),
        .posture_ok = 1, .enrolled = 1, .rate_ok = 1, .outstanding = 0
    };
    int verdict = 1, outcome = APPROVAL_OUT_ERROR;
    approval_decide(&facts, &verdict, &outcome);
    return finish(outcome, id, started, verdict == 0 && facts.signature_ok);
}

PAM_EXTERN int pam_sm_setcred(pam_handle_t *pamh, int flags, int argc, const char **argv) {
    (void)pamh; (void)flags; (void)argc; (void)argv;
    return PAM_IGNORE;
}
