# `removable-volume-files`

**Checks:** `RemovableVolumesAccess` (`Sources/SillMenuBar/RemovableVolumesAccess.swift`): TCC's
preflight answer read as an access, the row's words, whether a received-files folder is on
another disk, and the warning Received Files shows while Removable Volumes is refused or while
the chosen folder is no longer usable.

The warning is upstream Sill's (`RemovableVolumesPermission.filesWarning`, #491): a folder under
`/Volumes/` while macOS refuses Removable Volumes could not be saved to, and the app should say
that and where to allow it rather than only a generic writable-folder error. AppShare keeps its
own access type (no status row) but the same rule and wording, with its product name. Its
`folderWarning` adds the other answer: a folder that is gone, unmounted or read-only is not shown
as fine; the caller looks at the folder and passes the answer in, so the rule stays pure.

**Compiles:** `Sources/SillMenuBar/RemovableVolumesAccess.swift` alone with swiftc, the standard library only (`build.sh`).

```
Tests/checks/removable-volume-files/run.sh             compile and run the check
Tests/checks/removable-volume-files/run.sh --mutants   one-line mutants of RemovableVolumesAccess.swift; each must fail it
```
