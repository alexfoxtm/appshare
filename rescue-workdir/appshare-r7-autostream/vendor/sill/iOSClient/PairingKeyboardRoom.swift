import CoreGraphics

/// The connect screen's room while a pairing card has the keyboard. Pure: Tests/checks/
/// pairing-keyboard-room compiles it with swiftc.
enum PairingKeyboardRoom {
    /// On a phone the chooser gives the software keyboard its room while a field is edited, so the
    /// typed card's Pair action, its validation and Cancel scroll above the glass (a phone's number
    /// pad has no Return key). The Duo's half-fold keeps its column on the upper page, and an iPad's
    /// keyboard has Return: both keep the layout they had.
    static func givesRoom(isPhone: Bool, editing: Bool) -> Bool { isPhone && editing }

    /// The scroll view's height (ColumnOverFooter): the whole visible height when the footer is left
    /// out for the keyboard, else what the footer leaves.
    static func cardRoom(visibleHeight: CGFloat, footer: CGFloat, reservesFooter: Bool) -> CGFloat {
        reservesFooter ? visibleHeight - footer : visibleHeight
    }
}
