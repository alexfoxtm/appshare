# `mirror-spectator`

**Checks:** Each independent Mirror viewer gets only its own frames, parameter sets
and window list. Two viewers can select the same display with separate generations
and capture epochs. Neither can use the owner's input scope or receive private
messages. Leaving, rejoining and replacing the owner's publication preserve other
captures. Global Stop revokes them all. When a departed owner leaves a viewer still
mirroring, that viewer is promoted in place: its own frames and list keep passing, the
primary grant lets the normal owner path mint input, the scope rotates, and the old
owner's generation and scope are refused.

**Mutants:** `run.sh --mutants` changes one behavior at a time in its own copy of the sources (one
folder per mutant under `.build/checks/mirror-spectator/mutants/`, never the file itself) and requires
this check to fail on every one.

**Compiles:** `SillHost/ScopedPublication.swift` and `StreamProtocol/StreamMessage.swift`.
