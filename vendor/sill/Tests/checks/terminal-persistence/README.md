# Paired Terminal persistence

Run `bash Tests/checks/terminal-persistence/run.sh` from `vendor/sill`.
The check compiles the production Terminal manager, wire codec and Apple session store.
Disposable PTY and transport fixtures exercise the manager without launching any user shell
or connecting to a device. The store is reopened from disk in the check's build directory.
