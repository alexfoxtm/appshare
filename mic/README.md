# AppShare Microphone

AppShare uses this macOS Core Audio input to pass a paired device’s live voice to the shared app on the Mac. The device is input-only.

When you approve **Microphone** for a shared window, the device’s mic starts automatically as soon as that app starts reading AppShare Microphone, for example when you tap its voice chat button. It stops when the app stops reading. Lock, revoke, Stop and disconnect also stop it. The device must also allow it: **Share Microphone** turned on, OS microphone permission granted, and the app in the foreground.

Only the shared app hears the voice. The driver tells the signed AppShare host which processes are reading, but no one else. The host allows only the granted app’s own process, or a helper that app provably owns: inside its bundle, signed by the same team, and a child of the app’s process, as with Chromium and Electron audio helpers. The driver gives every other process reading at the same time silence. With nothing granted, nobody hears anything and the device stays off.

**Apps that pick their input.** Choose **AppShare Microphone** in the shared app’s input settings.

**Apps that use the Mac’s default input.** For windows you choose on a paired device, open **AppShare Settings → General** on the Mac and enable **Also make it the Mac’s default input for apps chosen on a device**. When you start a share from the Mac, enable **Also make it the Mac’s default input while sharing** in the share window. This changes the input for **every app on the Mac** until the share ends. AppShare then restores your previous input. If that input is gone, it uses the built-in microphone instead. AppShare leaves the input alone if another app is using the microphone when you share, for example during a call. If you pick another input yourself during the share, AppShare keeps your choice. The choice carries over to a window you switch to from the same device. AppShare writes the previous input to `~/Library/Application Support/AppShare/microphone-route.json` before switching. If AppShare crashes or is killed, it restores that input the next time it opens. AppShare Microphone can become the default input while this option is active.

## Build

Use Xcode Command Line Tools, CMake and the final signed executable or app bundle from the AppShare build. By default, the driver authorizes that exact build’s code-signing hash. An ad hoc host rebuild requires a matching driver rebuild.

For local updates with a stable signing identity, select the 40-digit fingerprint of a specific valid **Apple Development** code-signing identity and build with `APPSHARE_MAC_SIGN_IDENTITY=<fingerprint> bash scripts/build-mac-app.sh`. The Mac build uses the hardened runtime. Build the driver below against that signed app. The driver verifies Apple’s signing chain, the AppShare identifier, the exact signing certificate and its team. Later hardened AppShare builds signed with that same certificate can use the active driver. A different or renewed certificate requires a matching driver.

Switching from an existing exact-hash driver requires installing and activating the new driver once. Building a new app or driver has no effect on the driver already loaded by Core Audio.

```sh
build="$HOME/orca/tmp/appshare-microphone-build"
cmake -S mic -B "$build" -DCMAKE_BUILD_TYPE=Release \
  -DAPPSHARE_HOST_EXECUTABLE='/path/to/AppShare.app'
cmake --build "$build" --parallel
```

The bundle is `$build/AppShareMicrophone.driver`, signed locally with an ad hoc signature. The build fetches libASPL at the pinned revision in [CMakeLists.txt](CMakeLists.txt). The fixture build below can run without a signed host.

## Set up on the Mac

1. An administrator installs `AppShareMicrophone.driver` in `/Library/Audio/Plug-Ins/HAL/` and restarts the Mac. End active calls and recordings before restarting. When replacing a driver, stage the verified copy outside the HAL directory at `/Library/Audio/Plug-Ins/.AppShareMicrophone.incoming`. Set its ownership to `root:wheel`, move the old bundle to `/Library/Audio/Plug-Ins/AppShareMicrophone.pre-stable.rollback`, then move the staged copy to `/Library/Audio/Plug-Ins/HAL/AppShareMicrophone.driver`. Use unused staging and backup paths. If the final move fails, move the backup back into place. To roll back a successful install, move the new bundle out of the HAL folder, restore the backup to the original name, and restart again.
2. Open **AppShare Settings → General** on the Mac and enable **Use device microphones**. When you start a share from the Mac, also grant the device microphone in **Share Window…**. When you start from the device, use **Choose App** after turning the setting on.
3. Select **AppShare Microphone** in the Mac app’s input settings or use the temporary default described above. On Galaxy, open **Session controls → Settings** and turn on **Use this device as [app]’s microphone**. If Android asks for microphone access, choose **While using the app**. The same tap arms AppShare once permission is granted. On iPad, turn on **Share Microphone** and grant microphone access. Keep the paired device in the foreground.

If you opened a window before microphone setup finished, Galaxy’s microphone control will show **Choose App** when the driver becomes ready. Select the window again to request a fresh share. For a Mac-initiated share without a device picker, reopen **Share Window…** on the Mac and enable its microphone.

The driver uses a bounded in-memory sample buffer. Turning the mic off, ending the share or closing the input stops the feed and clears queued samples. The Mac’s default input changes only through the opt-in above. The default output and system-sound device never change.

## Verify

```sh
fixture="$HOME/orca/tmp/appshare-microphone-fixture"
cmake -S mic -B "$fixture" -DCMAKE_BUILD_TYPE=Release -DAPPSHARE_MIC_TEST_ONLY=ON
cmake --build "$fixture" --parallel
ctest --test-dir "$fixture" --output-on-failure
```

This in-process fixture uses generated samples. It verifies registration, the input format, writer rejection and silence after clearing the feed. It also verifies that the reader list, allow list and default-input switch are host-only, and that the device cannot be a default output or a system-sound device. The device-wide ReadInput stage always supplies silence. ProcessInput fills each authorized client’s buffer individually. With two concurrent clients, the allowed reader hears the signal and the other receives zeros, including after a buffer is reused. Revocation clears queued samples. With nothing allowed, both get silence. The fixture authenticates only its own process. Use the regular build for installation. The host side of demand binding and the default-input route is checked with fake processes and a fake Core Audio by `vendor/sill/Tests/checks/mic-route/run.sh` and its `--mutants`.

To qualify an installed build, confirm the AppShare host acknowledges the driver with the intended build running. Open the input from a Mac app and verify audible speech, then mute, lock, revoke and Stop while it is still open. Confirm each operation produces silence and that the default input and output stay the same. Repeat with no app reading, with the mobile app backgrounded, and on each physical device. Core Audio’s cross-process property transport, process identity validation inside `coreaudiod` and target app capture require this installed test. Also check these:

- Tap voice chat in the shared app. The device’s mic starts, and stops when the chat ends.
- Have a second app read AppShare Microphone at the same time. It hears silence.
- For the default-input option, confirm each of these:
  - The input is restored after Stop, a revoke, a lock, a disconnect, Quit and a forced kill followed by relaunch.
  - An input you choose during the share is kept.
  - The option refuses to switch while another app’s call is live.
  - The input stays the same during a window switch from the device.
- For Chromium and Electron apps, check that the audio helper's client info from `coreaudiod` matches the helper rule above. If the PID is not attributable, demand stays off (fail closed).

The HAL registration follows [Glass Microphone](https://github.com/Ntarasiuk/glass/tree/dd9629ef97ab22031d74c8c1f1194cc2c6360b40/native/glass-mic) and uses [libASPL](https://github.com/gavv/libASPL/tree/633e0f70203edd87d320fc5a3cae901e1363aac5). Both MIT notices ship in the driver bundle.
