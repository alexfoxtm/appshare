# `stream-rate`

**Checks:** the frame rate a hardware stream asks of the encoder and the capture at its size (Saffsanity/sill#122): the devices' rate while its pixel rate fits the 520 MP/s budget, else 90, 60, 48 or 30, never more than asked and never under 30 unless less was asked; exactly at the budget and one pixel over it, the software encoder (its own cap of 60) and no picture yet as asked

**Compiles:** `Sources/SillHost/StreamRate.swift`
