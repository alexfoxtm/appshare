# Areas

Lanes in different areas start at once. Two lanes in one area run one after the other.

| Area | Paths | Fast check |
| --- | --- | --- |
| Mac host | `vendor/sill/Sources/SillHost`, `vendor/sill/Sources/SillMenuBar`, `mic/` | The `vendor/sill/Tests/checks/<area>/run.sh` named in the plan, then `./scripts/build-mac-app.sh` |
| iOS client | `vendor/sill/iOSClient` | The `vendor/sill/Tests/checks/<area>/run.sh` named in the plan, then `./scripts/build-ipad.sh simulator` |
| Android client | `vendor/sill-android/app` | `cd vendor/sill-android && ./gradlew :app:testDebugUnitTest` |
| Shared protocol | `vendor/sill/Sources/StreamProtocol`, `vendor/sill-android/protocol` | `cd vendor/sill && Tests/checks/run-all.sh` for the named check, and `cd vendor/sill-android && ./gradlew :protocol:test` |
| Docs | `docs/`, `AGENTS.md`, `COORDINATOR.md`, `.github/` | `cd vendor/sill && Tests/checks/repo-rules/run.sh` |

Last bug hunt: none yet.
