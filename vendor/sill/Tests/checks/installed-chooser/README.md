# `installed-chooser`

**Checks:** `InstalledChooser` and `InstalledChooserReply` (`Sources/StreamProtocol/InstalledChooser.swift`): the installed-app section's two kind 202 asks and the one-shot open reply.

- The catalog request is exactly `{"action":"request","allApps":true}`: two keys, a JSON boolean, no page, offer, icons or previews, at most 512 bytes.
- The open ask is exactly `{"action":"open","offer":O,"id":C}`: three string keys, each key once, both ids canonical lowercase nonzero UUIDs and distinct. A malformed id (not a UUID, uppercase, the zero UUID, padded, or equal to the offer) is refused, on either side.
- The reply says `opened`, `alreadyOpen` or `couldNotOpen`, echoes the offer and row id, and carries the Mac's sentence at most 160 characters. An unknown result, another version or a malformed id drops the whole reply.

**Compiles:** `Sources/StreamProtocol/*.swift` with this folder's `main.swift`, as one module (`module.txt`).
