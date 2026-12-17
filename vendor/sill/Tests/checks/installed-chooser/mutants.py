"""InstalledChooser mutants (Sources/StreamProtocol/InstalledChooser.swift): each changes the wire
rule in one place, must compile and make installed-chooser/main.swift fail. usage: mutants.py ROOT"""
import os, sys
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import module
F = "Sources/StreamProtocol/InstalledChooser.swift"
M = [
    # The asks' bound (512 bytes, kind 202's cap).
    ("the request cap one byte short", F,
     "maxRequestBytes = WindowPickerMessage.maxPayloadBytes",
     "maxRequestBytes = WindowPickerMessage.maxPayloadBytes - 1"),
    ("a request one byte over the cap read", F,
     "guard payload.count <= maxRequestBytes,", "guard payload.count < maxRequestBytes,"),
    # The catalog request: exactly action and allApps true.
    ("the catalog request takes allApps false", F,
     "guard ask.allApps == true, ask.offer == nil", "guard ask.allApps != nil, ask.offer == nil"),
    ("a repeated key is still two keys", F,
     'Set(object.keys) == ["action", "allApps"], payload.filter({ $0 == 58 }).count == 2',
     'Set(object.keys) == ["action", "allApps"], payload.filter({ $0 == 58 }).count >= 2'),
    ("any other action is a catalog request", F,
     "        default:\n            return nil", "        default:\n            return .catalog"),
    # The open ask: exactly action, offer and id, both canonical and distinct.
    ("the open ask counts two colons", F,
     'Set(object.keys) == ["action", "offer", "id"], payload.filter({ $0 == 58 }).count == 3',
     'Set(object.keys) == ["action", "offer", "id"], payload.filter({ $0 == 58 }).count == 2'),
    ("a malformed offer opened", F,
     "isOpaqueID(offer), isOpaqueID(id), offer != id else { return nil }",
     "true, isOpaqueID(id), offer != id else { return nil }"),
    ("a malformed row id opened", F,
     "isOpaqueID(offer), isOpaqueID(id), offer != id else { return nil }",
     "isOpaqueID(offer), true, offer != id else { return nil }"),
    ("the row may be the offer", F,
     "isOpaqueID(id), offer != id else { return nil }", "isOpaqueID(id) else { return nil }"),
    ("the offer and the row swapped", F,
     "return .open(offer: offer, id: id)", "return .open(offer: id, id: offer)"),
    # An opaque id: a lowercase canonical UUID, never the zero one.
    ("the zero id is opaque", F,
     "WindowPickerMessage.isLowercaseUUID(text) && text != zeroID",
     "WindowPickerMessage.isLowercaseUUID(text)"),
    ("any text is opaque", F,
     "WindowPickerMessage.isLowercaseUUID(text) && text != zeroID", "true"),
    ("the zero id is another id", F,
     'public static let zeroID = "00000000-0000-0000-0000-000000000000"',
     'public static let zeroID = "00000000-0000-0000-0000-000000000001"'),
    # The open reply: a bounded payload naming a valid ask.
    ("the reply cap doubled", F,
     "guard payload.count <= InstalledChooser.maxReplyBytes,",
     "guard payload.count <= InstalledChooser.maxReplyBytes * 2,"),
    ("another version's reply taken", F,
     "reply.version == InstalledChooser.version", "reply.version >= 0"),
    ("a malformed row id reply taken", F,
     "InstalledChooser.isOpaqueID(reply.offer), InstalledChooser.isOpaqueID(reply.id),",
     "InstalledChooser.isOpaqueID(reply.offer), true,"),
    ("an id equal to the offer taken", F,
     "reply.offer != reply.id else { return nil }", "true else { return nil }"),
    ("the note not cut to the bound", F,
     "note: reply.note.map { $0.pickerBounded(InstalledChooser.maxNote) })", "note: reply.note)"),
    ("already open spelled otherwise", F,
     "        case alreadyOpen\n", '        case alreadyOpen = "alreadyopen"\n'),
]
sys.exit(0 if module.mutate("installed-chooser", M, sys.argv[1]) else 1)
