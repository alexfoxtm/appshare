"""InstalledChooser mutants (Sources/StreamProtocol/InstalledChooser.swift): each changes one rule,
must compile and make installed-chooser/main.swift fail. usage: mutants.py ROOT"""
import os, sys
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import module
F = "Sources/StreamProtocol/InstalledChooser.swift"
M = [
    # The two asks.
    ("the request's size cap doubled", F,
     "guard payload.count <= maxRequestBytes,", "guard payload.count <= maxRequestBytes * 2,"),
    ("the catalog's allApps unchecked", F,
     "guard ask.allApps == true, ask.offer == nil, ask.id == nil,", "guard ask.offer == nil, ask.id == nil,"),
    ("a repeated catalog key taken", F,
     "payload.filter({ $0 == 58 }).count == 2", "payload.filter({ $0 == 58 }).count >= 2"),
    ("a page rides the catalog request", F,
     ['Set(object.keys) == ["action", "allApps"]', "payload.filter({ $0 == 58 }).count == 2"],
     ['Set(object.keys).isSuperset(of: ["action"])', "payload.filter({ $0 == 58 }).count >= 2"]),
    ("a page rides the open ask", F,
     ['Set(object.keys) == ["action", "offer", "id"]', "payload.filter({ $0 == 58 }).count == 3"],
     ['Set(object.keys).isSuperset(of: ["action", "offer", "id"])', "payload.filter({ $0 == 58 }).count >= 3"]),
    # The ids of the open ask.
    ("a malformed offer taken", F,
     "isOpaqueID(offer), isOpaqueID(id), offer != id else { return nil }",
     "isOpaqueID(id), offer != id else { return nil }"),
    ("a malformed id taken", F,
     "isOpaqueID(offer), isOpaqueID(id), offer != id else { return nil }",
     "isOpaqueID(offer), offer != id else { return nil }"),
    ("an id equal to the offer taken", F,
     "isOpaqueID(offer), isOpaqueID(id), offer != id else { return nil }",
     "isOpaqueID(offer), isOpaqueID(id) else { return nil }"),
    ("the zero UUID taken", F,
     "WindowPickerMessage.isLowercaseUUID(text) && text != zeroID",
     "WindowPickerMessage.isLowercaseUUID(text)"),
    ("an uppercase id taken", F,
     "WindowPickerMessage.isLowercaseUUID(text) && text != zeroID",
     "WindowPickerMessage.isLowercaseUUID(text.lowercased()) && text != zeroID"),
    # The open reply.
    ("the reply's size cap doubled", F,
     "guard payload.count <= InstalledChooser.maxReplyBytes,",
     "guard payload.count <= InstalledChooser.maxReplyBytes * 2,"),
    ("the reply's version unchecked", F,
     "reply.version == InstalledChooser.version,", "reply.version >= 0,"),
    ("the reply's id unchecked", F,
     "InstalledChooser.isOpaqueID(reply.offer), InstalledChooser.isOpaqueID(reply.id),",
     "InstalledChooser.isOpaqueID(reply.offer),"),
    ("the reply's id equal to the offer taken", F,
     "InstalledChooser.isOpaqueID(reply.offer), InstalledChooser.isOpaqueID(reply.id),\n              reply.offer != reply.id else { return nil }",
     "InstalledChooser.isOpaqueID(reply.offer), InstalledChooser.isOpaqueID(reply.id) else { return nil }"),
    ("a long reply note kept", F,
     "note: reply.note.map { $0.pickerBounded(InstalledChooser.maxNote) })", "note: reply.note)"),
    ("the already-open word changed", F, "case alreadyOpen", 'case alreadyOpen = "already-open"'),
]
sys.exit(0 if module.mutate("installed-chooser", M, sys.argv[1]) else 1)
