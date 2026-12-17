#include "approval_codec.h"
#include "approval_verify.h"

#define PAM_SM_AUTH
#include <security/pam_modules.h>

#include <mach/message.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static void fail(const char *message) {
    fprintf(stderr, "approval: %s\n", message);
    exit(1);
}

static uint8_t *unhex(const char *text, size_t *out_len) {
    size_t n = strlen(text);
    if (n % 2 != 0) fail("odd hex");
    uint8_t *out = malloc(n / 2);
    if (out == NULL) fail("oom");
    for (size_t i = 0; i < n; i += 2) {
        unsigned value = 0;
        if (sscanf(text + i, "%2x", &value) != 1) fail("bad hex");
        out[i / 2] = (uint8_t)value;
    }
    *out_len = n / 2;
    return out;
}

static char *slurp_value(const char *file, const char *kind, const char *name) {
    FILE *in = fopen(file, "r");
    if (in == NULL) fail("open vectors");
    char *line = NULL;
    size_t cap = 0;
    char *found = NULL;
    while (getline(&line, &cap, in) != -1) {
        char *kind_end = strchr(line, ' ');
        if (kind_end == NULL) continue;
        *kind_end = 0;
        if (strcmp(line, kind) != 0) continue;
        char *name_end = strchr(kind_end + 1, ' ');
        if (name_end == NULL) continue;
        *name_end = 0;
        if (strcmp(kind_end + 1, name) != 0) continue;
        char *value = name_end + 1;
        size_t n = strlen(value);
        if (n && value[n - 1] == '\n') value[--n] = 0;
        found = malloc(n + 1);
        if (found == NULL) fail("oom");
        memcpy(found, value, n + 1);
        break;
    }
    free(line);
    fclose(in);
    if (found == NULL) fail(name);
    return found;
}

static uint8_t *hex_of(const char *file, const char *name, size_t *len) {
    char *text = slurp_value(file, "hex", name);
    uint8_t *bytes = unhex(text, len);
    free(text);
    return bytes;
}

static uint64_t num_of(const char *file, const char *name) {
    char *text = slurp_value(file, "u64", name);
    uint64_t value = strtoull(text, NULL, 10);
    free(text);
    return value;
}

static char *text_of(const char *file, const char *name) { return slurp_value(file, "text", name); }

static void expect_mem(const char *what, const uint8_t *got, size_t got_len, const uint8_t *want, size_t want_len) {
    if (got_len != want_len || memcmp(got, want, want_len) != 0) fail(what);
}

int main(int argc, char **argv) {
    if (argc != 2) fail("vectors path");
    const char *path = argv[1];
    if (approval_types_password() != 0) fail("password typing is implemented");
    char *module = text_of(path, "module_path");
    char *line = text_of(path, "sudo_line");
    if (strcmp(module, "/usr/local/libexec/appshare/pam_appshare.so") != 0) fail("module path");
    if (strcmp(approval_module_path(), module) != 0) fail("module constant");
    if (strcmp(line, "auth sufficient /usr/local/libexec/appshare/pam_appshare.so") != 0) fail("sudo line");
    if (strcmp(approval_sudo_line(), line) != 0) fail("sudo constant");
    if (strstr(approval_sudo_line(), "/usr/local/lib/pam/") != NULL) fail("unsafe module directory");
    if (strcmp(approval_sudo_requirement(), "identifier \"com.apple.sudo\" and anchor apple") != 0) fail("sudo requirement");
    const char *daemon = approval_daemon_requirement();
    if (strstr(daemon, "dev.appshare.mac.approval") == NULL || strstr(daemon, "5H4D7574Z4") == NULL
        || strstr(daemon, "80F731EE19E02914C4634D57E8F7B1ADDDD63FD2") == NULL) fail("daemon requirement");
    const char *host = approval_host_requirement();
    if (strstr(host, "dev.appshare.mac\"") == NULL || strstr(host, "5H4D7574Z4") == NULL) fail("host requirement");

    size_t raw_len = 0, sig_len = 0, spki_len = 0, other_len = 0, wrong_len = 0, expired_len = 0, expired_sig_len = 0;
    uint8_t *raw = hex_of(path, "sudo_challenge", &raw_len);
    uint8_t *sig = hex_of(path, "sudo_sig", &sig_len);
    uint8_t *spki = hex_of(path, "spki", &spki_len);
    uint8_t *other = hex_of(path, "other_spki", &other_len);
    uint8_t *wrong = hex_of(path, "wrong_nonce", &wrong_len);
    uint8_t *expired = hex_of(path, "expired_challenge", &expired_len);
    uint8_t *expired_sig = hex_of(path, "expired_sig", &expired_sig_len);
    approval_challenge parsed;
    if (!approval_parse_approve(raw, raw_len, &parsed)) fail("parse");
    if (parsed.uid != (uint32_t)num_of(path, "uid") || parsed.pid != (uint32_t)num_of(path, "pid")) fail("uid");
    char *user = text_of(path, "user");
    char *target = text_of(path, "target");
    char *tty = text_of(path, "tty");
    if (parsed.service_len != 4 || memcmp(parsed.service, "sudo", 4) != 0) fail("service");
    if (parsed.user_len != strlen(user) || memcmp(parsed.user, user, parsed.user_len) != 0) fail("user");
    if (parsed.target_len != strlen(target) || memcmp(parsed.target_user, target, parsed.target_len) != 0) fail("target");
    if (parsed.tty_len != strlen(tty) || memcmp(parsed.tty, tty, parsed.tty_len) != 0) fail("tty");
    size_t command_len = 0;
    uint8_t *command = hex_of(path, "command", &command_len);
    if (parsed.command_len != command_len || memcmp(parsed.command, command, command_len) != 0) fail("command");
    char *requested0 = text_of(path, "requested0");
    char *requested1 = text_of(path, "requested1");
    if (parsed.requested_count != 2) fail("requested count");
    if (parsed.requested_len[0] != strlen(requested0) || memcmp(parsed.requested_by[0], requested0, parsed.requested_len[0]) != 0) fail("requested0");
    if (parsed.requested_len[1] != strlen(requested1) || memcmp(parsed.requested_by[1], requested1, parsed.requested_len[1]) != 0) fail("requested1");
    if (parsed.issued_at != num_of(path, "issued") || parsed.expires_at != num_of(path, "expires")) fail("window");
    uint8_t encoded[8192];
    size_t encoded_len = 0;
    if (!approval_encode_approve(&parsed, encoded, sizeof encoded, &encoded_len)) fail("encode");
    expect_mem("re-encode", encoded, encoded_len, raw, raw_len);
    if (!approval_verify_p256(spki, spki_len, raw, raw_len, sig, sig_len)) fail("verify");
    if (approval_verify_p256(other, other_len, raw, raw_len, sig, sig_len)) fail("other key");
    if (approval_verify_p256(spki, spki_len, wrong, wrong_len, sig, sig_len)) fail("wrong nonce");
    if (!approval_verify_p256(spki, spki_len, expired, expired_len, expired_sig, expired_sig_len)) fail("expired crypto");

    approval_facts allow = {
        .parsed = 1, .purpose = 1, .service_is_sudo = 1, .issued_at = num_of(path, "issued"),
        .expires_at = num_of(path, "expires"), .now = num_of(path, "now"), .nonce_match = 1,
        .signature_ok = 1, .posture_ok = 1, .enrolled = 1, .rate_ok = 1, .outstanding = 0
    };
    int verdict = 1, outcome = -1;
    approval_decide(&allow, &verdict, &outcome);
    if (verdict != 0 || outcome != APPROVAL_OUT_APPROVED) fail("allow");
    approval_challenge expired_parsed;
    if (!approval_parse_approve(expired, expired_len, &expired_parsed)) fail("expired parse");
    approval_facts timed = allow;
    timed.issued_at = expired_parsed.issued_at;
    timed.expires_at = expired_parsed.expires_at;
    timed.now = num_of(path, "expired_now");
    approval_decide(&timed, &verdict, &outcome);
    if (verdict != 1 || outcome != APPROVAL_OUT_TIMEOUT) fail("timeout");
    approval_facts locked = allow;
    locked.posture_ok = 0;
    approval_decide(&locked, &verdict, &outcome);
    if (verdict != 1 || outcome != APPROVAL_OUT_LOCKED) fail("locked must not allow");
    approval_facts missing = allow;
    missing.enrolled = 0;
    approval_decide(&missing, &verdict, &outcome);
    if (verdict != 1 || outcome != APPROVAL_OUT_NO_APPROVER) fail("no approver");
    approval_facts bad = allow;
    bad.signature_ok = 0;
    approval_decide(&bad, &verdict, &outcome);
    if (verdict != 1 || outcome != APPROVAL_OUT_ERROR) fail("bad sig");

    size_t n = 0;
    uint8_t *truncated = hex_of(path, "truncated", &n);
    uint8_t *bad_domain = hex_of(path, "bad_domain", &n);
    uint8_t *oversize = hex_of(path, "oversize", &n);
    approval_challenge junk;
    if (approval_parse_approve(truncated, 40, &junk) || approval_parse_approve(bad_domain, raw_len, &junk)
        || approval_parse_approve(oversize, 8193, &junk)) fail("reject");
    if (approval_parse_approve(raw, 10, &junk) != 0) fail("truncation");

    size_t enroll_len = 0, enroll_sig_len = 0;
    uint8_t *enroll = hex_of(path, "enroll_challenge", &enroll_len);
    uint8_t *enroll_sig = hex_of(path, "enroll_sig", &enroll_sig_len);
    uint8_t mac[32], pin[32], nonce[32];
    uint64_t issued = 0, expires = 0;
    if (!approval_parse_enroll(enroll, enroll_len, mac, pin, nonce, &issued, &expires)) fail("enroll");
    if (!approval_verify_p256(spki, spki_len, enroll, enroll_len, enroll_sig, enroll_sig_len)) fail("enroll sig");

    size_t frame_len = 0, id_len = 0;
    uint8_t *frame = hex_of(path, "frame_request", &frame_len);
    uint8_t *request_id = hex_of(path, "request_id", &id_len);
    uint8_t op = 0, id[8];
    if (!approval_parse_frame(frame, frame_len, &op, id) || op != 1 || memcmp(id, request_id, 8) != 0) fail("frame request");
    uint8_t *approve = hex_of(path, "frame_approve", &frame_len);
    if (!approval_parse_frame(approve, frame_len, &op, id) || op != 2) fail("frame approve");
    uint8_t *decline = hex_of(path, "frame_decline", &frame_len);
    if (!approval_parse_frame(decline, frame_len, &op, id) || op != 3) fail("frame decline");

    char code[7];
    if (!approval_compare(raw, raw_len, spki, spki_len, code)) fail("compare");
    char *comparison = text_of(path, "comparison");
    if (strcmp(code, comparison) != 0) fail("comparison");

    char xml[4096];
    if (!approval_record_xml(501, mac, pin, spki, "ios", "secureEnclave", num_of(path, "issued"), "iPhone", xml, sizeof xml)) fail("plist encode");
    size_t plist_len = 0;
    uint8_t *plist = hex_of(path, "plist", &plist_len);
    expect_mem("plist", (const uint8_t *)xml, strlen(xml), plist, plist_len);

    size_t before_len = 0, after_len = 0, removed_len = 0;
    uint8_t *before = hex_of(path, "sudo_before", &before_len);
    uint8_t *after = hex_of(path, "sudo_after", &after_len);
    uint8_t *removed = hex_of(path, "sudo_removed", &removed_len);
    char inserted[4096], again[4096], gone[4096];
    char before_text[2048];
    if (before_len >= sizeof before_text) fail("before size");
    memcpy(before_text, before, before_len);
    before_text[before_len] = 0;
    if (!approval_sudo_insert(before_text, inserted, sizeof inserted)) fail("insert");
    expect_mem("insert bytes", (const uint8_t *)inserted, strlen(inserted), after, after_len);
    if (strstr(inserted, "/usr/local/lib/pam/") != NULL) fail("inserted unsafe path");
    if (!approval_sudo_insert(inserted, again, sizeof again) || strcmp(again, inserted) != 0) fail("idempotent");
    if (!approval_sudo_remove(inserted, gone, sizeof gone)) fail("remove");
    expect_mem("remove", (const uint8_t *)gone, strlen(gone), removed, removed_len);
    if (!approval_forbidden_path("/etc/pam.d/sudo_local") || approval_forbidden_path("/tmp/appshare-sudo-local-test")) fail("path guard");

    char log[160];
    char *log_line = text_of(path, "log_line");
    if (!approval_log_line(request_id, "sudo", APPROVAL_OUT_APPROVED, "iPhone", 12, log, sizeof log)) fail("log");
    if (strcmp(log, log_line) != 0) fail("log line");
    if (!approval_log_line(request_id, "sudo", APPROVAL_OUT_APPROVED, "sudo/bin", 1, log, sizeof log)) fail("log sanitize call");
    if (strstr(log, "device=-") == NULL || strstr(log, "durationMs=1") == NULL || strstr(log, "durationMs=01") != NULL) fail("log shape");

    approval_path_fact facts[6];
    for (int i = 0; i < 5; i++) facts[i] = (approval_path_fact){ .uid = 0, .mode = 0755, .kind = 1 };
    facts[5] = (approval_path_fact){ .uid = 0, .mode = 0444, .kind = 2 };
    if (!approval_path_allows(facts, 6)) fail("path allows");
    facts[2] = (approval_path_fact){ .uid = 501, .mode = 0775, .kind = 1 };
    if (approval_path_allows(facts, 6)) fail("path refuses a user-writable component");
    for (int i = 0; i < 6; i++) facts[i] = (approval_path_fact){ .uid = 0, .mode = 0755, .kind = 1 };
    facts[5] = (approval_path_fact){ .uid = 0, .mode = 0755, .kind = 3 };
    if (approval_path_allows(facts, 6)) fail("symlink");

    audit_token_t token;
    memset(&token, 0, sizeof token);
    if (approval_peer_matches_token(&token, sizeof token, daemon) != 0) fail("zero token");
    if (approval_peer_matches_token(&token, 4, daemon) != 0) fail("short token");
    if (pam_sm_setcred(NULL, 0, 0, NULL) != PAM_IGNORE || PAM_IGNORE != 25) fail("setcred");

    int mutated = 0, rejected = 0;
    for (int step = 0; step < 200; step++) {
        uint8_t copy[8192];
        size_t len = raw_len;
        memcpy(copy, raw, raw_len);
        if (step % 3 == 0 && len > 0) len--;
        else if (step % 3 == 1 && len < sizeof copy) copy[len++] = (uint8_t)step;
        else if (len > 0) copy[step % len] ^= 0xff;
        mutated++;
        if (!approval_parse_approve(copy, len, &junk)) rejected++;
    }
    if (mutated != 200 || rejected < 1) fail("fuzz");
    fputs("approval: c ok\n", stdout);
    return 0;
}
