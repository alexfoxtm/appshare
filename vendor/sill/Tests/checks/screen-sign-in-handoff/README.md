# `screen-sign-in-handoff`

**Checks:** AppShare's sign-in handoff on the Mac (`Hello.screenSignInHandoff`, an `open` with body [2], kind 206 ops
9–11; ScreenSignInPolicy.Handoff, ScreenSignInFence.Unlock, ScreenSignInRelay, ScreenSignInHandoffHolder). Pure: the raw
fence tells this user's verified unlock (`own`, only from a look with the screen unlocked and this user on the console)
apart from loginwindow's note alone (`pending`) and from read loss or another user (`no`), and a late note of the same
unlock changes nothing; the verdict; the lease (first renew within 10 s, 15 s absence, 90 s until a grant, a renew or a
grant after a lapse revives nothing); the gate's 8 s settle; every fact that releases the held socket; `release` and
`renew` taken only for the exact holder or pending [2] of the same connection and token, never creating anything; the
list's `screenSignInHandoff` only beside the display offer; the channel stops only after an acknowledged picture of a
negotiated [2], drops a crossed ack or input while stopped, ends after the verification window, hands off once, and
refuses release on [1]. End to end against a fake Screen Sharing on an ephemeral 127.0.0.1 port (synthetic ARD
handshake, synthetic 64x48 screen, a fixture fence): the stop seen first by the relay's callback or by the relay itself,
the verifying look, one `handoff` and no picture after the fence, not one byte (request, key, pointer) to Screen Sharing
after it while stopped or held, an unrequested update never forwarded, the session still open when held, release closing
it; read loss, no look in time, the device's release while stopped, a FIN while stopped, [1] and an unacknowledged
picture all closing it, never held; Screen Sharing's end after the hold reaching the holder; Apple's disconnect then the
lock releasing it.

**Compiles:** `Sources/StreamProtocol/*.swift`, `Sources/SillHost/LockPolicy.swift`,
`Sources/SillHost/ScreenSignInRFB.swift`, `Sources/SillHost/ScreenSignInPolicy.swift`,
`Sources/SillHost/ScreenSignInService.swift`, `Sources/SillHost/ScreenSignInScreen.swift`,
`Sources/SillHost/ScreenSignInDisplays.swift`, `Sources/SillHost/ScreenSignInPicture.swift`,
`Sources/SillHost/ScreenSignInRelay.swift`, `Sources/SillHost/ScreenSignInHandoff.swift`.

No Screen Sharing, launchd, credentials, input posting, display or lock setting is touched: the relay's TEST ONLY seams
(`proveBefore`, `proveAfter`, `consoleAccount`, `displayRevisionNow`, `mainRegion`, `serverPort`) stand in for them.
