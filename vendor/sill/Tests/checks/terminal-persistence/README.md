# Paired Terminal persistence

Run `bash Tests/checks/terminal-persistence/run.sh` from `vendor/sill`.
The check compiles the production Terminal manager, wire codec and Apple session store.
The store is reopened from disk with the real saved-Mac serializer. The restart check also runs a
real PTY in a synthetic keeper process, on a private test socket, across normal broker exit and
SIGKILL. It checks the kernel peer proof and rejection of unsigned code using the production gate.
A test-only injection admits the unsigned fixture brokers to exercise the keeper lifecycle.
