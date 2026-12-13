#include "approval_codec.h"

#include <CommonCrypto/CommonDigest.h>
#include <stdio.h>
#include <string.h>

static const uint8_t kApproveDomain[20] = {
    'A','p','p','S','h','a','r','e','-','A','p','p','r','o','v','e','-','v','1', 0
};
static const uint8_t kEnrollDomain[19] = {
    'A','p','p','S','h','a','r','e','-','E','n','r','o','l','l','-','v','1', 0
};

const char *approval_module_path(void) { return "/usr/local/libexec/appshare/pam_appshare.so"; }
const char *approval_sudo_line(void) { return "auth sufficient /usr/local/libexec/appshare/pam_appshare.so"; }
const char *approval_sudo_requirement(void) { return "identifier \"com.apple.sudo\" and anchor apple"; }
const char *approval_host_requirement(void) {
    return "anchor apple generic and identifier \"dev.appshare.mac\""
           " and certificate 1[field.1.2.840.113635.100.6.2.1] exists"
           " and certificate leaf[subject.OU] = \"5H4D7574Z4\""
           " and certificate leaf = H\"80F731EE19E02914C4634D57E8F7B1ADDDD63FD2\"";
}
const char *approval_daemon_requirement(void) {
    return "anchor apple generic and identifier \"dev.appshare.mac.approval\""
           " and certificate 1[field.1.2.840.113635.100.6.2.1] exists"
           " and certificate leaf[subject.OU] = \"5H4D7574Z4\""
           " and certificate leaf = H\"80F731EE19E02914C4634D57E8F7B1ADDDD63FD2\"";
}
int approval_types_password(void) { return 0; }

static uint16_t read_u16(const uint8_t *p) { return (uint16_t)((p[0] << 8) | p[1]); }
static uint32_t read_u32(const uint8_t *p) {
    return ((uint32_t)read_u16(p) << 16) | read_u16(p + 2);
}
static uint64_t read_u64(const uint8_t *p) {
    return ((uint64_t)read_u32(p) << 32) | read_u32(p + 4);
}
static void write_u16(uint8_t *p, uint16_t v) { p[0] = (uint8_t)(v >> 8); p[1] = (uint8_t)v; }
static void write_u32(uint8_t *p, uint32_t v) { write_u16(p, (uint16_t)(v >> 16)); write_u16(p + 2, (uint16_t)v); }
static void write_u64(uint8_t *p, uint64_t v) { write_u32(p, (uint32_t)(v >> 32)); write_u32(p + 4, (uint32_t)v); }

static int hex_nibble(uint8_t b) {
    if (b >= '0' && b <= '9') return b - '0';
    if (b >= 'a' && b <= 'f') return b - 'a' + 10;
    return -1;
}

static int valid_utf8(const uint8_t *p, size_t n) {
    size_t i = 0;
    while (i < n) {
        uint8_t b = p[i];
        int need;
        uint32_t min, point;
        if (b < 0x80) { i++; continue; }
        if ((b & 0xe0) == 0xc0) { need = 2; min = 0x80; point = b & 0x1f; }
        else if ((b & 0xf0) == 0xe0) { need = 3; min = 0x800; point = b & 0x0f; }
        else if ((b & 0xf8) == 0xf0) { need = 4; min = 0x10000; point = b & 0x07; }
        else return 0;
        if (i + (size_t)need > n) return 0;
        for (int s = 1; s < need; s++) {
            uint8_t c = p[i + (size_t)s];
            if ((c & 0xc0) != 0x80) return 0;
            point = (point << 6) | (c & 0x3f);
        }
        if (point < min || point > 0x10ffff || (point >= 0xd800 && point <= 0xdfff)) return 0;
        i += (size_t)need;
    }
    return 1;
}

static int unescape(const uint8_t *in, size_t n, uint8_t *out, size_t *out_len) {
    if (n > APPROVAL_MAX_TLV) return 0;
    size_t w = 0;
    for (size_t i = 0; i < n;) {
        if (in[i] != '\\') {
            if (w >= APPROVAL_MAX_TLV) return 0;
            out[w++] = in[i++];
            continue;
        }
        if (i + 1 >= n) return 0;
        if (in[i + 1] == '\\') {
            if (w >= APPROVAL_MAX_TLV) return 0;
            out[w++] = '\\';
            i += 2;
            continue;
        }
        if (in[i + 1] != 'x' || i + 3 >= n) return 0;
        int hi = hex_nibble(in[i + 2]), lo = hex_nibble(in[i + 3]);
        if (hi < 0 || lo < 0) return 0;
        uint8_t value = (uint8_t)((hi << 4) | lo);
        if (!(value < 0x20 || value == 0x7f)) return 0;
        if (w >= APPROVAL_MAX_TLV) return 0;
        out[w++] = value;
        i += 4;
    }
    if (!valid_utf8(out, w)) return 0;
    *out_len = w;
    return 1;
}

static int escape(const uint8_t *in, size_t n, uint8_t *out, size_t *out_len) {
    static const char hex[] = "0123456789abcdef";
    size_t w = 0;
    for (size_t i = 0; i < n; i++) {
        uint8_t b = in[i];
        if (b == '\\') {
            if (w + 2 > APPROVAL_MAX_TLV) return 0;
            out[w++] = '\\'; out[w++] = '\\';
        } else if (b < 0x20 || b == 0x7f) {
            if (w + 4 > APPROVAL_MAX_TLV) return 0;
            out[w++] = '\\'; out[w++] = 'x';
            out[w++] = (uint8_t)hex[b >> 4];
            out[w++] = (uint8_t)hex[b & 0x0f];
        } else {
            if (w + 1 > APPROVAL_MAX_TLV) return 0;
            out[w++] = b;
        }
    }
    uint8_t back[513];
    size_t back_len = 0;
    if (!unescape(out, w, back, &back_len) || back_len != n || memcmp(back, in, n) != 0) return 0;
    *out_len = w;
    return 1;
}

static int take_field(const uint8_t *bytes, size_t length, size_t *offset, int *type, uint8_t *text, size_t *text_len) {
    if (*offset + 3 > length) return 0;
    int kind = bytes[*offset];
    uint16_t len = read_u16(bytes + *offset + 1);
    if (kind < 1 || kind > 6 || len > APPROVAL_MAX_TLV) return 0;
    if (*offset + 3 + len > length) return 0;
    if (!unescape(bytes + *offset + 3, len, text, text_len)) return 0;
    *type = kind;
    *offset += 3 + len;
    return 1;
}

int approval_parse_approve(const uint8_t *bytes, size_t length, approval_challenge *out) {
    if (bytes == NULL || out == NULL || length < APPROVAL_HEADER_LEN || length > APPROVAL_MAX_CHALLENGE) return 0;
    if (memcmp(bytes, kApproveDomain, 20) != 0) return 0;
    uint8_t purpose = bytes[20];
    if (purpose != 1 && purpose != 2) return 0;
    memset(out, 0, sizeof *out);
    out->purpose = purpose;
    memcpy(out->mac_fp, bytes + 21, 32);
    memcpy(out->device_pin, bytes + 53, 32);
    memcpy(out->approval_fp, bytes + 85, 32);
    memcpy(out->nonce, bytes + 117, 32);
    out->issued_at = read_u64(bytes + 149);
    out->expires_at = read_u64(bytes + 157);
    out->uid = read_u32(bytes + 165);
    out->pid = read_u32(bytes + 169);
    int seen[7] = {0};
    size_t offset = APPROVAL_HEADER_LEN;
    while (offset < length) {
        int type = 0;
        uint8_t text[513];
        size_t text_len = 0;
        if (!take_field(bytes, length, &offset, &type, text, &text_len)) return 0;
        seen[type]++;
        if (type < 6 && seen[type] != 1) return 0;
        if (type == 6 && seen[6] > APPROVAL_MAX_REQUESTED) return 0;
        uint8_t *dest = NULL;
        size_t *dest_len = NULL;
        if (type == 1) { dest = out->service; dest_len = &out->service_len; }
        else if (type == 2) { dest = out->user; dest_len = &out->user_len; }
        else if (type == 3) { dest = out->target_user; dest_len = &out->target_len; }
        else if (type == 4) { dest = out->tty; dest_len = &out->tty_len; }
        else if (type == 5) { dest = out->command; dest_len = &out->command_len; }
        else {
            dest = out->requested_by[out->requested_count];
            dest_len = &out->requested_len[out->requested_count];
            out->requested_count++;
        }
        memcpy(dest, text, text_len);
        *dest_len = text_len;
    }
    if (offset != length) return 0;
    for (int type = 1; type <= 5; type++) if (seen[type] != 1) return 0;
    if (purpose == 1 && (out->service_len != 4 || memcmp(out->service, "sudo", 4) != 0)) return 0;
    return 1;
}

static int append_field(uint8_t *out, size_t cap, size_t *used, uint8_t type, const uint8_t *text, size_t text_len) {
    uint8_t escaped[512];
    size_t elen = 0;
    if (!escape(text, text_len, escaped, &elen)) return 0;
    if (*used + 3 + elen > cap) return 0;
    out[(*used)++] = type;
    write_u16(out + *used, (uint16_t)elen);
    *used += 2;
    memcpy(out + *used, escaped, elen);
    *used += elen;
    return 1;
}

int approval_encode_approve(const approval_challenge *in, uint8_t *out, size_t cap, size_t *out_len) {
    if (in == NULL || out == NULL || out_len == NULL) return 0;
    if ((in->purpose != 1 && in->purpose != 2) || in->requested_count < 0 || in->requested_count > 8) return 0;
    if (cap < APPROVAL_HEADER_LEN) return 0;
    memcpy(out, kApproveDomain, 20);
    out[20] = in->purpose;
    memcpy(out + 21, in->mac_fp, 32);
    memcpy(out + 53, in->device_pin, 32);
    memcpy(out + 85, in->approval_fp, 32);
    memcpy(out + 117, in->nonce, 32);
    write_u64(out + 149, in->issued_at);
    write_u64(out + 157, in->expires_at);
    write_u32(out + 165, in->uid);
    write_u32(out + 169, in->pid);
    size_t used = APPROVAL_HEADER_LEN;
    if (!append_field(out, cap, &used, 1, in->service, in->service_len)) return 0;
    if (!append_field(out, cap, &used, 2, in->user, in->user_len)) return 0;
    if (!append_field(out, cap, &used, 3, in->target_user, in->target_len)) return 0;
    if (!append_field(out, cap, &used, 4, in->tty, in->tty_len)) return 0;
    if (!append_field(out, cap, &used, 5, in->command, in->command_len)) return 0;
    for (int i = 0; i < in->requested_count; i++) {
        if (!append_field(out, cap, &used, 6, in->requested_by[i], in->requested_len[i])) return 0;
    }
    if (used > APPROVAL_MAX_CHALLENGE) return 0;
    *out_len = used;
    return 1;
}

int approval_parse_enroll(const uint8_t *bytes, size_t length, uint8_t mac[32], uint8_t pin[32], uint8_t nonce[32],
                          uint64_t *issued, uint64_t *expires) {
    if (bytes == NULL || length != APPROVAL_ENROLL_LEN || memcmp(bytes, kEnrollDomain, 19) != 0) return 0;
    memcpy(mac, bytes + 19, 32);
    memcpy(pin, bytes + 51, 32);
    memcpy(nonce, bytes + 83, 32);
    *issued = read_u64(bytes + 115);
    *expires = read_u64(bytes + 123);
    return 1;
}

int approval_parse_frame(const uint8_t *bytes, size_t length, uint8_t *op, uint8_t id[8]) {
    if (bytes == NULL || op == NULL || length < 9 || length > APPROVAL_MAX_FRAME) return 0;
    uint8_t kind = bytes[0];
    if (kind < 1 || kind > 6) return 0;
    const uint8_t *body = bytes + 9;
    size_t body_len = length - 9;
    if ((kind == 3 || kind == 4) && body_len != 0) return 0;
    if (kind == 2 && (body_len == 0 || body_len > APPROVAL_SIG_MAX)) return 0;
    if (kind == 1) {
        approval_challenge challenge;
        if (!approval_parse_approve(body, body_len, &challenge)) return 0;
    }
    if (kind == 5) {
        uint8_t mac[32], pin[32], nonce[32];
        uint64_t issued = 0, expires = 0;
        if (!approval_parse_enroll(body, body_len, mac, pin, nonce, &issued, &expires)) return 0;
    }
    if (kind == 6) {
        if (body_len < 8) return 0;
        uint16_t spki_len = read_u16(body);
        if (spki_len != APPROVAL_SPKI_LEN || body_len < 2u + spki_len + 2u) return 0;
        uint16_t sig_len = read_u16(body + 2 + spki_len);
        if (sig_len == 0 || sig_len > APPROVAL_SIG_MAX) return 0;
        size_t att_at = 2u + spki_len + 2u + sig_len;
        if (body_len < att_at + 4) return 0;
        uint32_t att_len = read_u32(body + att_at);
        if (att_len > 4096 || att_at + 4 + att_len != body_len) return 0;
    }
    memcpy(id, bytes + 1, 8);
    *op = kind;
    return 1;
}

int approval_compare(const uint8_t *challenge, size_t challenge_len, const uint8_t *spki, size_t spki_len, char out[7]) {
    if (challenge == NULL || spki == NULL || challenge_len > APPROVAL_MAX_CHALLENGE || spki_len > 256) return 0;
    uint8_t digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_CTX ctx;
    CC_SHA256_Init(&ctx);
    CC_SHA256_Update(&ctx, challenge, (CC_LONG)challenge_len);
    CC_SHA256_Update(&ctx, spki, (CC_LONG)spki_len);
    CC_SHA256_Final(digest, &ctx);
    uint32_t n = 0;
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) n = (n * 256u + digest[i]) % 1000000u;
    snprintf(out, 7, "%06u", n);
    return 1;
}

int approval_path_allows(const approval_path_fact *facts, int count) {
    if (facts == NULL || count != 6) return 0;
    for (int i = 0; i < count; i++) {
        if (facts[i].uid != 0 || (facts[i].mode & 022) != 0) return 0;
        if (facts[i].kind == 0 || facts[i].kind == 3) return 0;
        if (i < count - 1) {
            if (facts[i].kind != 1) return 0;
        } else if (facts[i].kind != 2) {
            return 0;
        }
    }
    return 1;
}

static const char *kBegin = "# BEGIN AppShare";
static const char *kEnd = "# END AppShare";

static int count_needle(const char *text, const char *needle) {
    int count = 0;
    size_t n = strlen(needle);
    for (const char *p = text; (p = strstr(p, needle)) != NULL; p += n) count++;
    return count;
}

static int region(const char *text, size_t *start, size_t *end) {
    int begins = count_needle(text, kBegin);
    int ends = count_needle(text, kEnd);
    if (begins > 1 || ends > 1 || begins != ends) return 0;
    if (begins == 0) { *start = 0; *end = 0; return 1; }
    const char *b = strstr(text, kBegin);
    const char *e = strstr(text, kEnd);
    if (b == NULL || e == NULL || e < b) return 0;
    *start = (size_t)(b - text);
    *end = (size_t)(e - text) + strlen(kEnd);
    if (text[*end] == '\n') (*end)++;
    return 1;
}

static int block(char *out, size_t cap, size_t *len) {
    int n = snprintf(out, cap, "%s\n%s\n%s\n", kBegin, approval_sudo_line(), kEnd);
    if (n < 0 || (size_t)n >= cap) return 0;
    *len = (size_t)n;
    return 1;
}

int approval_sudo_insert(const char *text, char *out, size_t cap) {
    if (text == NULL || out == NULL) return 0;
    size_t start = 0, end = 0;
    if (!region(text, &start, &end)) return 0;
    char piece[256];
    size_t piece_len = 0;
    if (!block(piece, sizeof piece, &piece_len)) return 0;
    size_t text_len = strlen(text);
    size_t prefix = start;
    const char *suffix = text + end;
    size_t extra = 0;
    int add_nl = 0;
    if (start == 0 && end == 0) {
        prefix = text_len;
        suffix = "";
        if (text_len > 0 && text[text_len - 1] != '\n') add_nl = 1;
        extra = (size_t)add_nl;
    }
    if (prefix + extra + piece_len + strlen(suffix) + 1 > cap) return 0;
    memcpy(out, text, prefix);
    size_t used = prefix;
    if (add_nl) out[used++] = '\n';
    memcpy(out + used, piece, piece_len);
    used += piece_len;
    memcpy(out + used, suffix, strlen(suffix) + 1);
    return 1;
}

int approval_sudo_remove(const char *text, char *out, size_t cap) {
    if (text == NULL || out == NULL) return 0;
    size_t start = 0, end = 0;
    if (!region(text, &start, &end)) return 0;
    if (start == 0 && end == 0) {
        if (strlen(text) + 1 > cap) return 0;
        memcpy(out, text, strlen(text) + 1);
        return 1;
    }
    if (start + strlen(text + end) + 1 > cap) return 0;
    memcpy(out, text, start);
    memcpy(out + start, text + end, strlen(text + end) + 1);
    return 1;
}

int approval_forbidden_path(const char *path) {
    static const char *prefixes[] = {"/etc", "/private/etc", "/usr/local", "/Library", "/System", "/private/var/root"};
    if (path == NULL || path[0] != '/') return 1;
    for (size_t i = 0; i < sizeof prefixes / sizeof prefixes[0]; i++) {
        size_t n = strlen(prefixes[i]);
        if (strncmp(path, prefixes[i], n) == 0 && (path[n] == '\0' || path[n] == '/')) return 1;
    }
    return 0;
}

void approval_decide(const approval_facts *facts, int *verdict, int *outcome) {
    *verdict = 1;
    if (!facts->posture_ok) { *outcome = APPROVAL_OUT_LOCKED; return; }
    if (!facts->enrolled) { *outcome = APPROVAL_OUT_NO_APPROVER; return; }
    if (!facts->parsed || facts->purpose != 1 || !facts->service_is_sudo) { *outcome = APPROVAL_OUT_ERROR; return; }
    if (facts->outstanding || !facts->rate_ok) { *outcome = APPROVAL_OUT_ERROR; return; }
    int window = facts->expires_at >= facts->issued_at
        && facts->expires_at - facts->issued_at >= 10000
        && facts->expires_at - facts->issued_at <= 60000;
    if (!window || facts->now < facts->issued_at) { *outcome = APPROVAL_OUT_ERROR; return; }
    if (facts->now > facts->expires_at) { *outcome = APPROVAL_OUT_TIMEOUT; return; }
    if (!facts->nonce_match || !facts->signature_ok) { *outcome = APPROVAL_OUT_ERROR; return; }
    *verdict = 0;
    *outcome = APPROVAL_OUT_APPROVED;
}

static const char *outcome_name(int outcome) {
    switch (outcome) {
    case APPROVAL_OUT_APPROVED: return "approved";
    case APPROVAL_OUT_DECLINED: return "declined";
    case APPROVAL_OUT_TIMEOUT: return "timeout";
    case APPROVAL_OUT_NO_APPROVER: return "noApprover";
    case APPROVAL_OUT_LOCKED: return "locked";
    case APPROVAL_OUT_ERROR: return "error";
    default: return NULL;
    }
}

int approval_log_line(const uint8_t id[8], const char *purpose, int outcome, const char *device, uint64_t duration_ms,
                      char *out, size_t cap) {
    if (id == NULL || purpose == NULL || out == NULL) return 0;
    if (strcmp(purpose, "sudo") != 0 && strcmp(purpose, "enroll") != 0) return 0;
    const char *name = outcome_name(outcome);
    if (name == NULL) return 0;
    char safe[33];
    const char *shown = "-";
    if (device != NULL) {
        size_t n = strlen(device);
        int ok = n > 0 && n <= 32;
        for (size_t i = 0; ok && i < n; i++) {
            unsigned char b = (unsigned char)device[i];
            int letter = (b >= 'A' && b <= 'Z') || (b >= 'a' && b <= 'z') || (b >= '0' && b <= '9');
            if (!letter && b != ' ' && b != '.' && b != '_' && b != '-') ok = 0;
        }
        if (ok) { memcpy(safe, device, n + 1); shown = safe; }
    }
    int wrote = snprintf(out, cap, "approval id=%02x%02x%02x%02x%02x%02x%02x%02x purpose=%s outcome=%s device=%s durationMs=%llu",
                         id[0], id[1], id[2], id[3], id[4], id[5], id[6], id[7], purpose, name, shown,
                         (unsigned long long)duration_ms);
    return wrote > 0 && (size_t)wrote < cap;
}

static int b64_encode(const uint8_t *in, size_t n, char *out, size_t cap) {
    static const char table[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    size_t need = 4 * ((n + 2) / 3);
    if (need + 1 > cap) return 0;
    size_t w = 0;
    for (size_t i = 0; i < n; i += 3) {
        uint32_t v = (uint32_t)in[i] << 16;
        if (i + 1 < n) v |= (uint32_t)in[i + 1] << 8;
        if (i + 2 < n) v |= in[i + 2];
        out[w++] = table[(v >> 18) & 63];
        out[w++] = table[(v >> 12) & 63];
        out[w++] = (i + 1 < n) ? table[(v >> 6) & 63] : '=';
        out[w++] = (i + 2 < n) ? table[v & 63] : '=';
    }
    out[w] = 0;
    return 1;
}

static int xml_name(const char *name, char *out, size_t cap) {
    if (name == NULL || name[0] == '\0') return 0;
    size_t n = strlen(name);
    if (n > 64) return 0;
    size_t w = 0;
    for (size_t i = 0; i < n; i++) {
        unsigned char b = (unsigned char)name[i];
        if (b < 0x20 || b == 0x7f) return 0;
        const char *rep = NULL;
        if (b == '&') rep = "&amp;";
        else if (b == '<') rep = "&lt;";
        else if (b == '>') rep = "&gt;";
        if (rep != NULL) {
            size_t rn = strlen(rep);
            if (w + rn >= cap) return 0;
            memcpy(out + w, rep, rn);
            w += rn;
        } else {
            if (w + 1 >= cap) return 0;
            out[w++] = (char)b;
        }
    }
    out[w] = 0;
    return 1;
}

int approval_record_xml(uint32_t uid, const uint8_t mac[32], const uint8_t pin[32], const uint8_t spki[91],
                        const char *platform, const char *protection, uint64_t enrolled_at, const char *display_name,
                        char *out, size_t cap) {
    int ios = platform && protection && strcmp(platform, "ios") == 0 && strcmp(protection, "secureEnclave") == 0;
    int android = platform && protection && strcmp(platform, "android") == 0 && strcmp(protection, "strongBox") == 0;
    if (!ios && !android) return 0;
    char name[256], spki_b64[160], pin_b64[80], mac_b64[80];
    if (!xml_name(display_name, name, sizeof name)) return 0;
    if (!b64_encode(spki, 91, spki_b64, sizeof spki_b64)) return 0;
    if (!b64_encode(pin, 32, pin_b64, sizeof pin_b64)) return 0;
    if (!b64_encode(mac, 32, mac_b64, sizeof mac_b64)) return 0;
    int n = snprintf(out, cap,
                     "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
                     "<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n"
                     "<plist version=\"1.0\">\n"
                     "<dict>\n"
                     "<key>approvalSPKI</key>\n"
                     "<data>%s</data>\n"
                     "<key>devicePin</key>\n"
                     "<data>%s</data>\n"
                     "<key>displayName</key>\n"
                     "<string>%s</string>\n"
                     "<key>enrolledAt</key>\n"
                     "<integer>%llu</integer>\n"
                     "<key>macFingerprint</key>\n"
                     "<data>%s</data>\n"
                     "<key>platform</key>\n"
                     "<string>%s</string>\n"
                     "<key>protection</key>\n"
                     "<string>%s</string>\n"
                     "<key>uid</key>\n"
                     "<integer>%u</integer>\n"
                     "<key>version</key>\n"
                     "<integer>1</integer>\n"
                     "</dict>\n"
                     "</plist>\n",
                     spki_b64, pin_b64, name, (unsigned long long)enrolled_at, mac_b64, platform, protection, uid);
    return n > 0 && (size_t)n < cap;
}
