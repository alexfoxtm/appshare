# Releases

The version board is on GitHub. This file is a pointer and a short summary.

- [0.7.0](https://github.com/alexfoxtm/appshare/milestone/1) is closed.
- [0.7.1](https://github.com/alexfoxtm/appshare/milestone/2) is the previous prerelease.
- [0.7.2](https://github.com/alexfoxtm/appshare/milestone/3) was not shipped.
- [0.7.3](https://github.com/alexfoxtm/appshare/milestone/4) is the current prerelease.
- [0.7.4](https://github.com/alexfoxtm/appshare/milestone/5) is the next version.
- Each feature or fix is one issue, with its acceptance criteria, labels, and milestone.
- Desktop switching stays off. Work that is not on the open milestone stays in the backlog.

## 0.7.0

One signed build of the phone and Mac work that had already landed.

Shipped as [v0.7.0-rc.1](https://github.com/alexfoxtm/appshare/releases/tag/v0.7.0-rc.1), build 372. The Mac tag is `mac-v0.7.0-rc.1`.

## 0.7.1

Send Files survives a return to the foreground. The window chooser offers installed apps. A paired phone can be the Mac's microphone. Zoom commands animate when motion is allowed.

Shipped as [v0.7.1-rc.1](https://github.com/alexfoxtm/appshare/releases/tag/v0.7.1-rc.1), build 374. The Mac tag is `mac-v0.7.1-rc.1`. Desktop switching stays off.

## 0.7.2

If AppShare is killed while a phone is the microphone, the next launch restores the previous default input, so the person does not have to open System Settings (#48). Desktop switching stays off. This version was not shipped.

Open goals, not shipped yet: Mirror controls move into the Duo side bar (#54). A failure is shown where it happened: a failed send gets its own row (#56), a failed phone connection and a refused share are shown (#57, #61), a terminal failure stays on screen (#59), the files list has empty and failed states (#60), and a failed observability export is shown (#65). The phone settings, navigation and layout regions get accessibility names (#58, #62, #64), as do the Android mirror controls (#63). The file-outcomes, phone-microphone indicator, pairing exchange and installed-chooser checks gain mutants that each fail the check (#66, #67, #68, #69).

## 0.7.3

Send files opens the device files browser (#60). Duo Mirror controls follow the reported side bar, and a left rail keeps the window list tappable (#54). Loading names, a failed export, Android Mirror names, and iOS zoom animation are included. Desktop switching stays off.

Shipped as [v0.7.3-rc.1](https://github.com/alexfoxtm/appshare/releases/tag/v0.7.3-rc.1). iOS build 376, Android build 377. The Mac tag is `mac-v0.7.3-rc.1`, build 378.

A refused share stays on 0.7.4 with the incoming-share plugin off (#61). The microphone-restore follow-up stays open (#48).
