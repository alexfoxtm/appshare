#!/bin/bash
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if grep -Eq 'print\(|NSLog|Logger\(' \
    Sources/SillHost/UnlockDialogSession.swift \
    Sources/SillHost/RelatedUnlockDialog.swift \
    Sources/StreamProtocol/UnlockDialog.swift; then
    echo 'FAIL unlock dialog logs'
    exit 1
fi
if grep -n 'kAXValueAttribute' Sources/SillHost/UnlockDialogSession.swift | grep -vi 'kAXStaticTextRole'; then
    echo 'FAIL unlock dialog reads a value that is not the card static text'
    exit 1
fi
python3 "$here/../module.py" "$name" "$root" "$out/check"
