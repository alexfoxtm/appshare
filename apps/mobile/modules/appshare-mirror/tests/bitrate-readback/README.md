# Bitrate readback harness

A pure JS model of the Mirror quality readback, run without a device. It
feeds native-shaped kind 16 payloads into a model of the Galaxy session, lets
a model of the Mac answer each kind 17 change, and asserts what is read back
before and after every quality preset change: the Mac's target, the running
stream line, this device's pin, and the value still waiting.

It proves the readback model, not the picture. **The visible sharpness proof
needs the Galaxy**: this is a pure JS harness with no device, encoder, decoder
or display in the loop, so it cannot say a High stream looks sharper. It also
does not prove the shipped Kotlin and Swift agree; it proves the model of
their rules written here is consistent, and the native suites and the Galaxy
hold the real ends.

## What it models

- **Device: `MirrorHostSettings.kt` and `MirrorSession.kt`** (`apps/mobile/modules/appshare-mirror/android`).
  Kind 16 is parsed as strictly as the module does (a mistyped field rejects
  the whole message, unknown fields are ignored, `choices` is advisory). One
  change waits at a time, carrying a token; only the kind 16 whose `answering`
  is that token settles it. A confirmed change pins the field with the value it
  replaced; Auto sends that value back while the pin still names what the Mac
  runs in the same home/away domain, and writes nothing otherwise. A pin is
  retired by any host update that moves its field or the domain.
- **Mac: `StreamProtocol/HostSettings.swift`, `SillHost/DeviceSettings.swift`,
  `SillHost/StreamCoordinator.swift`** (the AppShare host export). A change is
  checked for exact membership in the Mac's choices, laid over the target, and
  answered with one kind 16 carrying the token. The answer reports the target
  as it now stands but the pipeline as it last started; the restart publishes
  the new running line after it.

The fixtures are synthetic vectors, not a capture, and the model is a
hand-written port of the rules above - the production code is the Kotlin and
Swift, which this harness never runs.

## Fixture vectors

Four vectors, all on a 756 x 490-point shared window captured from a 2x
display:

| id                | rate    | capture scale | encoded pixels |
| ----------------- | ------- | ------------- | -------------- |
| `60fps-retina`    | 60 fps  | 2 (Retina)    | 1512 x 980     |
| `60fps-standard`  | 60 fps  | 1 (Standard)  | 756 x 490      |
| `120fps-retina`   | 120 fps | 2 (Retina)    | 1512 x 980     |
| `120fps-standard` | 120 fps | 1 (Standard)  | 756 x 490      |

Kind 16's running line carries the per-60 preset, not the encoder's scaled
target: Low reads 4 Mbps and High 25 at either rate. The encoder itself gets
`bitrate × fps / 60` (8 and 50 at 120 fps), which the harness asserts
separately.

Each vector runs the same story: Low -> High raises the target at once and the
running line on the restart; a refusal keeps the target, the line and the kept
preset; Auto restores the value from before the pin, target first and line
after. A capture scale change moves only the encoded size, and a frame rate
change moves the running rate only as the panel takes it.

## Run it

```sh
cd apps/mobile
vp test run --project unit modules/appshare-mirror/tests/bitrate-readback
```

No device, simulator or network: Node and the mobile unit test project only.
A failure prints the whole readback (`target ...; running ...; pinned ...;
pending ...`) beside the expected one.
