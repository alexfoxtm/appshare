# `file-transfer`

**Checks:** Mac → Galaxy file-transfer credit headroom, media priority deferral, exact `ViewerCredit` byte accounting, non-moving idle deadlines, and structured send outcomes (`FileTransferCreditPolicy`, `FileSendSession`, `ViewerCredit`). Apple receipt storage (`AppleFileReceipt`): exact multi-chunk and zero-byte files in a private disposable directory, and cleanup on a bad offset or hash.

**Compiles:** `Sources/SillHost/FileTransferCreditPolicy.swift`, `Sources/SillHost/FramePacing.swift`, `Sources/StreamProtocol/FileTransfer.swift`, `Sources/StreamProtocol/StreamMessage.swift`, `Sources/StreamProtocol/Switcher.swift`, `Sources/StreamProtocol/ScopedDivider.swift`, and `iOSClient/AppleFileReceipt.swift` via `module.py`.
