# `running-apps`

**Checks:** the Running list's rows (`RunningApps`). A regular app with no process id (pid -1) is one row, identified by bundle id, and an on-screen window owned by a helper whose bundle id extends that app's is a choice of that row, not a row of its own. Two such apps stay two rows. An accessory helper, the open and save panel service, the virtual machine service, and AppShare itself are not rows. An ordinary regular app stays, including one whose bundle id extends another regular app, and so does a scoped owner that is not a helper of a listed app.

**Compiles:** `Sources/SillHost/RunningApps.swift` with `WindowPickerBroker.swift`, `LastSharedAppStore.swift`, `ScopedPublication.swift`, and the StreamProtocol sources in `module.txt`.
