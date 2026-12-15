# `keychain-startup`

**Checks:** Only an absent item takes the create path. Blocked and failed
lookups retain their OSStatus. A stalled startup read returns control to the
main actor, and the background retry recovers the same key and paired list.
A timed child process tests password lookup and private-key signing against
an ACL in a disposable file-based keychain. The fixture verifies that the
blocked items were preserved and restores the user keychain search list.

**Compiles:** `KeychainIdentityStore.swift`, `HostIdentityStartup.swift`,
`HostIdentity.swift`, `OriginPolicy.swift`, and `Sources/StreamProtocol`.
