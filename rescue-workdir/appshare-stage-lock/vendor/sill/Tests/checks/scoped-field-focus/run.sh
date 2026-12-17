#!/bin/bash
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if grep -Eq '(Logger|print|NSLog)\(|AXUIElementSetAttributeValue' Sources/SillHost/Scoped{FocusedKeyboard,KeyboardDelivery}.swift; then
    echo 'FAIL focused input contains logging or an AX attribute write'
    exit 1
fi
python3 "$here/../module.py" "$name" "$root" "$out/check"
