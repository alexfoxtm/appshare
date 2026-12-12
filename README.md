<p align="center">
  <img src="./assets/prod/appshare-web-icon-192x192.png" width="80" height="80" alt="AppShare logo" />
</p>

<h1 align="center">AppShare</h1>

An unofficial fork based on the T3 Code source code. It is not affiliated with, endorsed by, or maintained by T3 Tools, Inc.

This repository contains the AppShare mobile client for iPhone, iPad, and Android.

## Build the mobile app

The fork can generate native projects and bundle the mobile app. Pairing with a Mac and live Mirror streaming still require host and native integration.

AppShare 0.7 disables incoming shares on iOS and Android. Use a clean prebuild to remove
previously generated share-sheet entries. Save any local changes in `apps/mobile/ios` and
`apps/mobile/android` before running this command, which recreates those projects.

```bash
pnpm install
cd apps/mobile
pnpm exec expo prebuild --clean --no-install
```

## Contributing

- Read [CONTRIBUTING.md](./CONTRIBUTING.md) before you report a bug or open a pull request.
- Build from source with the [development runbook](./docs/operations/00_development.md#first-checkout). The [architecture overview](./docs/internals/01_architecture.md) explains how it works.

## License

The source code in this repository is licensed under the [MIT License](./LICENSE), including the upstream copyright notice required by its terms.

This is an independent fork. Its name, artwork, and identity are its own; no rights to any third party's trademarks, branding, or trade dress are granted by the MIT license. See [TRADEMARK.md](./TRADEMARK.md) for the upstream trademark and branding policy this fork follows.
