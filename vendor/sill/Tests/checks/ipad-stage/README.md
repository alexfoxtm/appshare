# `ipad-stage`

**Checks:** `scripts/stage-ipad-app.sh` (2026-11-26, branch `ipad-profile-refresh`), in a throwaway git repository with its test hooks (a fake build and verifier, fixed Xcode and Go lines; never xcodebuild or the real ios-developer folder): the first run builds and stamps the IPA's sha256, the inputs hash, head, version, build, Xcode and Go; the next run skips; a commit outside the inputs or an uncommitted change skips; an input commit, another Xcode or Go, `--force` or an IPA that is not the stamp's rebuilds; a failed build or inventory check keeps the stored IPA and stamp; no temporary file or lock is left; a dead owner's lock is taken over; a missing input fails. `coverage.py`: the real input list covers everything Sill.xcodeproj builds from (its paths outside iOSClient, the package products it links and their targets, the binary target's `network`) and what the script reads from the export, and dropping any input is noticed

**Compiles:** nothing: `run.sh` (bash) runs the script; `coverage.py` reads `Sill.xcodeproj` and `swift package dump-package`

New compilations reserve a build with `scripts/next-build-number.py`. Cached IPA reuse retains the build, `--force` advances it, and an inventory reporting another build is refused while the preceding IPA and stamp are kept. The fixture uses its own allocator state.
