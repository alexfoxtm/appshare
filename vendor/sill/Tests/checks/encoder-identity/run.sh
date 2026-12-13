#!/bin/bash
# EncoderIdentity (Sources/SillHost/EncoderIdentity.swift): what a measured VideoToolbox
# identity means. Unknown stays unknown, a measured software session is never hardware, and a
# created session takes the size only when the identity does not contradict it.
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
swiftc -O Sources/SillHost/EncoderIdentity.swift "$here/main.swift" -o "$out/check"
"$out/check"
