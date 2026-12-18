# `picker-cards`

**Checks:** the Apple window picker grid keeps a 4 second refresh, a denser column count, window cards separate from compact app rows, a missing thumbnail as a compact row, a picture key that survives a new offer, a reloaded Apps row whose app id changed still matches while Claude does not match Claude (2), a picture key shared by same-titled windows that is never a stable picture, a retry that reopens the tapped same-titled window instead of its twin, and the Windows/Apps switch gives each button at least the iOS 44 pt minimum target (`AppShareDesign.MinTarget.ios`) with the selected state still visible and desktop switching off (issue #165).

**Compiles:** `iOSClient/PickerCardModel.swift`; `iOSClient/PickerCardGrid.swift` is read as source text, not compiled or built.
