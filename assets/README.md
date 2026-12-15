# Brand icons

The three Icon Composer projects are the source of truth for full application icons:

- `dev/app-icon.icon`
- `preview/app-icon.icon`
- `prod/app-icon.icon`

Each project uses `text.svg` for the AppShare mark and `background.svg` for the background layer.

Run the repository icon export task from the repository root to regenerate the tracked iOS, Linux, Windows, and web assets. Exporting the macOS PNGs requires Icon Composer on macOS.

The tracked exports per variant are:

- `appshare-ios-1024.png`
- `appshare-macos-1024.png`
- `appshare-universal-1024.png`
- `appshare-windows.ico`
- `appshare-web-favicon.ico`, `appshare-web-favicon-16x16.png`, `appshare-web-favicon-32x32.png`
- `appshare-web-apple-touch-180.png`
- `appshare-web-icon-192x192.png`, `appshare-web-icon-512x512.png`

`prod/mark.svg` is the standalone AppShare mark used as a source for derivative artwork.

## macOS exports

Icon Composer's command-line exporter does not expose the `macOS pre-Tahoe` preset. A plain command-line `macOS` export is full bleed and is not suitable for the desktop app, so the tracked macOS PNGs are kept with the classic macOS safe area: the opaque icon body is 824×824, inset 100 pixels on every side.

## Android launcher artwork

Android masks the central 72dp of a 108dp adaptive canvas, so the Icon Composer exports cannot be used directly. The Android artwork is instead rendered from the same SVG sources:

- `apps/mobile/assets/android-icon-foreground.png` and `android-icon-mark.png`: the shared transparent AppShare mark, sized to stay inside the safe zone for both the adaptive foreground and Android's monochrome themed icon
- `apps/mobile/assets/android-icon-background-dev.png` and `-preview.png`: full-bleed variant artwork. Production uses a solid color.

Rerun the export after changing a layer SVG.
