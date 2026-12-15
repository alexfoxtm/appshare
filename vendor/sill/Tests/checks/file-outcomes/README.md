# `file-outcomes`

**Checks:** Send File's outcome in the native menu (`Sources/SillMenuBar/StatusItemController.swift`,
`MenuBuilder`). One transfer shows one status row from its phase: "Preparing file…", "Waiting for
acceptance", "Sending · 42%" or "Transfer verified" (never "Saved" for an outgoing verification),
with the file's name and the device under it (a failure keeps its reason instead). Cancel stays
while it runs; once it ended, Send File
returns when another device is eligible and Dismiss clears that exact result. A failure keeps the
existing user-safe reason. A locked Mac keeps the outcome but drops the file's and the device's
names. Each transfer has its own identity, so Cancel and Dismiss built for an old one never act
on a newer transfer, even when it shows the same file, device and phase; a dismissal also carries
the finished phase it showed, so a result that changed since is not cleared unseen. Incoming
Reveal and Dismiss keep carrying their own transfer's token.

**Compiles:** `MenuEntry`, `LoginState` and `MenuBuilder`'s pure members from
`StatusItemController.swift`, `IncomingFileSummary`, `DiscoveryStatus`, `shortName` and
`statusLineHelp` from `StatusText.swift`, `FileTransferStatus` from
`Sources/SillHost/FileTransferSender.swift` and `IncomingFileStatus` from
`Sources/SillHost/HostFileReceiver.swift`, extracted verbatim by `extract.py`; `main.swift`
stands in for the rest of their modules. The failure case also reads the controller's Cancel and
dismissal handlers and the coordinator's guards as text.
