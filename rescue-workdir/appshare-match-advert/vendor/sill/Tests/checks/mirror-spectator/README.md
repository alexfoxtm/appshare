# `mirror-spectator`

**Checks:** Each independent Mirror viewer gets only its own frames, parameter sets
and window list. Two viewers can select the same display with separate generations
and capture epochs. Neither can use the owner's input scope or receive private
messages. Leaving, rejoining and replacing the owner's publication preserve other
captures. Global Stop revokes them all.

**Compiles:** `SillHost/ScopedPublication.swift` and `StreamProtocol/StreamMessage.swift`.
