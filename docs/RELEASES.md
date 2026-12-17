# Releases

The version board is on GitHub. This file is a pointer and a short summary.

- [0.7.0](https://github.com/alexfoxtm/appshare/milestone/1) is closed.
- [0.7.1](https://github.com/alexfoxtm/appshare/milestone/2) is the current prerelease.
- [0.7.2](https://github.com/alexfoxtm/appshare/milestone/3) is the next version.
- [0.7.3](https://github.com/alexfoxtm/appshare/milestone/4) follows 0.7.2.
- Each feature or fix is one issue, with its acceptance criteria, labels, and milestone.
- Desktop switching stays off. Work that is not on the open milestone stays in the backlog.

## 0.7.0

One signed build of the phone and Mac work that had already landed.

Shipped as [v0.7.0-rc.1](https://github.com/alexfoxtm/appshare/releases/tag/v0.7.0-rc.1), build 372. The Mac tag is `mac-v0.7.0-rc.1`.

## 0.7.1

Send Files survives a return to the foreground. The window chooser offers installed apps. A paired phone can be the Mac's microphone. Zoom commands animate when motion is allowed.

Shipped as [v0.7.1-rc.1](https://github.com/alexfoxtm/appshare/releases/tag/v0.7.1-rc.1), build 374. The Mac tag is `mac-v0.7.1-rc.1`. Desktop switching stays off.

## 0.7.2

If AppShare is killed while a phone is the microphone, the next launch restores the previous default input, so the person does not have to open System Settings (#48). Desktop switching stays off.

Open goals, not shipped yet: Mirror controls move into the Duo side bar (#54). A failure is shown where it happened: a failed send gets its own row (#56), a failed phone connection and a refused share are shown (#57, #61), a terminal failure stays on screen (#59), the files list has empty and failed states (#60), and a failed observability export is shown (#65). The phone settings, navigation and layout regions get accessibility names (#58, #62, #64), as do the Android mirror controls (#63). The file-outcomes, phone-microphone indicator, pairing exchange and installed-chooser checks gain mutants that each fail the check (#66, #67, #68, #69).

## 0.7.3

Follows 0.7.2. This version holds the overflow: thin Mac checks and polish that do not build the iOS client. The file-transfer, microphone-trust, hidden-window and keychain-startup checks gain mutants that each fail the check (#70, #71, #72, #73). Desktop switching stays off.
