# `approval`

**Checks:** the sudo approval codec in design.md sections 3 and 4. One vector file is read by Swift and C: the challenge bytes, the P-256 signature, the enrollment record, the kind 220 frames, the comparison code, the log line, and the sudo_local block. A non-success is ignore. A locked Mac, a missing phone, a bad signature, a timeout, and a second outstanding request never become an allow. The module path is `/usr/local/libexec/appshare/pam_appshare.so`. Every component from `/` through the `.so` must be root-owned and not group- or world-writable. `pam_sm_setcred(NULL)` returns `PAM_IGNORE`. A zero audit token does not match the daemon requirement. Password typing is refused.

**Compiles:** `Sources/ApprovalCore/Approval.swift`, `Sources/ApprovalCore/ApprovalAttestation.swift`, and `Tests/checks/approval/main.swift` with swiftc. The C codec, the verifier, and `pam_appshare.c` with clang. The check does not install the module and does not run sudo.
