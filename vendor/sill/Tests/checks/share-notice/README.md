# `share-notice`

**Checks:** the live share's warning in the native menu (`Sources/SillMenuBar/StatusItemController.swift`) and its ownership (`Sources/SillHost/LiveShareNote.swift`): the current share's own note appears beside Stop Sharing while this Mac shares a window or Virtual Desktop, a long note is carried whole, an unrelated Virtual Desktop or Mirror never inherits an earlier share's note, retirement drops it, and a resolved or empty note leaves no warning

**Compiles:** `Sources/SillHost/LiveShareNote.swift` as it is, and `StatusItemController.swift`'s `ShareNotice`, extracted verbatim (`extract.py`), with no AppKit or SwiftUI
