#include "approval_verify.h"

#include <Security/Security.h>
#include <string.h>

static const uint8_t kP256Prefix[26] = {
    0x30, 0x59, 0x30, 0x13, 0x06, 0x07, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01,
    0x06, 0x08, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x03, 0x01, 0x07, 0x03, 0x42, 0x00
};

int approval_verify_p256(const uint8_t *spki, size_t spki_len, const uint8_t *message, size_t message_len,
                         const uint8_t *signature, size_t signature_len) {
    if (spki == NULL || message == NULL || signature == NULL) return 0;
    if (spki_len != 91 || memcmp(spki, kP256Prefix, 26) != 0) return 0;
    if (signature_len == 0 || signature_len > 128 || message_len == 0 || message_len > 8192) return 0;
    CFDataRef point = CFDataCreate(NULL, spki + 26, 65);
    int bits = 256;
    CFNumberRef size = CFNumberCreate(NULL, kCFNumberIntType, &bits);
    const void *keys[] = { kSecAttrKeyType, kSecAttrKeyClass, kSecAttrKeySizeInBits };
    const void *vals[] = { kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeyClassPublic, size };
    CFDictionaryRef attrs = CFDictionaryCreate(NULL, keys, vals, 3, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CFErrorRef error = NULL;
    SecKeyRef key = point && attrs ? SecKeyCreateWithData(point, attrs, &error) : NULL;
    if (error) { CFRelease(error); error = NULL; }
    CFDataRef msg = CFDataCreate(NULL, message, message_len);
    CFDataRef sig = CFDataCreate(NULL, signature, signature_len);
    int ok = 0;
    if (key && msg && sig) {
        ok = SecKeyVerifySignature(key, kSecKeyAlgorithmECDSASignatureMessageX962SHA256, msg, sig, &error) ? 1 : 0;
    }
    if (error) CFRelease(error);
    if (sig) CFRelease(sig);
    if (msg) CFRelease(msg);
    if (key) CFRelease(key);
    if (attrs) CFRelease(attrs);
    if (size) CFRelease(size);
    if (point) CFRelease(point);
    return ok;
}

int approval_peer_matches_token(const void *token, size_t token_len, const char *requirement) {
    if (token == NULL || requirement == NULL || token_len != sizeof(audit_token_t) || requirement[0] == '\0') return 0;
    CFDataRef tokenData = CFDataCreate(NULL, token, (CFIndex)token_len);
    if (tokenData == NULL) return 0;
    const void *keys[] = { kSecGuestAttributeAudit };
    const void *vals[] = { tokenData };
    CFDictionaryRef attrs = CFDictionaryCreate(NULL, keys, vals, 1, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    SecCodeRef code = NULL;
    OSStatus status = attrs ? SecCodeCopyGuestWithAttributes(NULL, attrs, kSecCSDefaultFlags, &code) : errSecParam;
    CFStringRef text = CFStringCreateWithCString(NULL, requirement, kCFStringEncodingUTF8);
    SecRequirementRef req = NULL;
    if (text) SecRequirementCreateWithString(text, kSecCSDefaultFlags, &req);
    int ok = 0;
    if (status == errSecSuccess && code && req) {
        ok = SecCodeCheckValidity(code, kSecCSDefaultFlags, req) == errSecSuccess;
    }
    if (req) CFRelease(req);
    if (text) CFRelease(text);
    if (code) CFRelease(code);
    if (attrs) CFRelease(attrs);
    CFRelease(tokenData);
    return ok;
}
