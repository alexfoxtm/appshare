# `screen-sign-in`

**Checks:** AppShare's sign-in at the owner's locked Mac through Apple's Screen Sharing (`Hello.screenSignIn`,
`WindowList.screenSignIn`, kind 206), with fake RFB peers and no credentials: the frozen frame codec (ops, token,
bodies, reasons) and what it refuses; the authentication-only relay filter (the version rewritten to 3.8, the device's
3.8 required, the security list cut to Apple's type 30 alone, a server without 30 or with none refused, the device's
choice 30, bounded Diffie-Hellman parameters, the 128-byte encrypted block passed through, one result: a refusal passed
on and ended, a success never an unlock, then only the host's own shared ClientInit and a ServerInit consumed and never
passed, nothing of the device's after the result, byte-by-byte chunking, floods); who is offered it; the single-use
token per connection and lock stamp, its cool-down and attempt cap; one channel's flow control (one `data` outstanding
per direction, no replay after its end), its timeouts and the `locked` outcome; launchd's job as launchctl prints it;
the raw lock fence; and the lock's list keeping the offer only at this user's locked screen. The interactive view
(`screenSignInDisplay`, an `open` with body [1]): the list's display offer only beside the locked offer; the device's
pointer and keys taken exactly as `ScreenSignIn.validInteraction` takes them and mapped onto the screen; the host's fixed
SetPixelFormat, Raw-only SetEncodings and update requests; Raw rectangles assembled byte by byte into a bounded
framebuffer, other encodings, unknown messages, rectangles outside the screen and long cut text refused, the framebuffer
discarded at the end; the ServerInit's size kept and never passed; a 1280-pixel JPEG under `maxPictureBytes`; one
picture outstanding with `data`, at most one per interval; no input routed before a picture was acknowledged; the
first-picture timeout, the 120 s limit (`locked`), an unlock's `close`, the plain wait after the screen goes, an input
flood; authentication only unchanged.

**Compiles:** `Sources/StreamProtocol/*.swift`, `Sources/SillHost/LockPolicy.swift`,
`Sources/SillHost/ScreenSignInRFB.swift`, `Sources/SillHost/ScreenSignInPolicy.swift`,
`Sources/SillHost/ScreenSignInService.swift`, `Sources/SillHost/ScreenSignInScreen.swift`,
`Sources/SillHost/ScreenSignInPicture.swift`, `Sources/SillHost/ScreenSignInDisplays.swift`.

The display fixture checks the main display rectangle at logical and Retina framebuffer sizes, offsets for
displays left of or above the main display, clipping of fragmented raw rectangles, the resulting bitmap colours,
and the absolute coordinates of pointer events.
