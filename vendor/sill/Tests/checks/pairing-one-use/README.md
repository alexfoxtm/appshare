# `pairing-one-use`

**Checks:** a pairing QR secret pairs once, and so does a six-digit typed code (five wrong guesses stop it; it expires after 5 minutes). The typed code runs `PairingPAKE`: the device sends Ya, the Mac answers Yb and proof_M, the device answers proof_D. A code that paired is never offered again, including when its window is opened again. A wrong code costs a try, and a relay, which sees a different TLS key on each leg, agrees on neither the six digits nor either proof. Codes Match is unchanged: one side's yes waits, both yes trust, and a no declines. A comparison's answer names the request its row was drawn for: one for a replaced request, or a yes after that row's deadline, changes no vote.

**Mutants:** `run.sh --mutants` changes one behavior at a time in its own copy of the sources (one
folder per mutant under `.build/checks/pairing-one-use/mutants/`, never the file itself) and requires
this check to fail on every one.

**Compiles:** `Sources/SillHost/PairingWindow.swift` and `Sources/StreamProtocol/OneUsePairCode.swift`
with StreamProtocol, AddressList, OriginPolicy and DoorPolicy as one module with `main.swift`
(`module.txt`, `module.py`).
