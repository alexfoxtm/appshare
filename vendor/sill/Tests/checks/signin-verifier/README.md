# `signin-verifier`

**Checks:** AppShare's on-demand sign-in verifier daemon's proof (`Sources/SignInVerifierCore`), unprivileged, with
real loopback TCP between the check and child copies of itself standing in for the server on ephemeral ports (never
5900, Screen Sharing, launchd, XPC or SMAppService): the exact reciprocal tuple proves; a wrong source or server port,
the server's port as the source, a caller that is not the host's executable or is signed otherwise, a genuine signed
caller that does not own the socket, the server as the caller, a job pid that is another process or not the far end,
one process holding both ends, a server not at its path, not signed as required or not launchd's root child, a
duplicated source descriptor, a descriptor cap or deadline exceeded, and no time all fail; libproc's records refused
for another user's process; launchd's job as launchctl prints it; the derived code-signing requirement and what it
refuses (injected identifiers and teams, malformed pins; ad-hoc code has none); the frozen contract names and XPC
selector; and the embedded launchd plist's exact keys. `--mutants` weakens one step at a time (17).

**Compiles:** `Sources/SignInVerifierCore/*.swift` (module.txt) with main.swift.
