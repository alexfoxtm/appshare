"""Mutants of Sources/SillHost/MacDockOffers.swift and Sources/StreamProtocol/MacDock.swift."""
import os, sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))
import module

O = "Sources/SillHost/MacDockOffers.swift"
P = "Sources/StreamProtocol/MacDock.swift"

MUTANTS = [
    ("an open resolves for another key", O,
     "let live = offers[session], live.key == key, live.scope == scope,", "let live = offers[session], live.scope == scope,"),
    ("an open resolves under another selection", O,
     "live.key == key, live.scope == scope, now < live.expires,", "live.key == key, now < live.expires,"),
    ("a catalog never expires", O,
     "live.scope == scope, now < live.expires,", "live.scope == scope,"),
    ("an older catalog resolves", O,
     "live.id.uuidString.lowercased() == offer,", "true,"),
    ("opens are not spaced", O,
     "now - last < Self.openSpacing { return .tooSoon }", "now - last < 0 { return .tooSoon }"),
    ("revocation keeps the key's catalogs", O,
     "offers = offers.filter { $0.value.key != key }", "offers = offers.filter { _ in true }"),
    ("a catalog is not capped", O,
     "entries.prefix(MacDock.maxApps)", "entries.prefix(1000)"),
    ("folders and files are Dock apps", O,
     "$0.isFileURL && $0.pathExtension == \"app\" } == true", "$0.isFileURL } == true"),
    ("any tile is a Dock app", O,
     "tile.subrole == applicationSubrole && tile.url", "tile.url"),
    ("the Dock's list order wins over its axis", O,
     "if positions.count == kept.count, kept.count > 1 {", "if false {"),
    ("a side Dock is read left to right", O,
     "let vertical = (ys.max()! - ys.min()!) > (xs.max()! - xs.min()!)", "let vertical = false"),
    ("a repeated app shows twice", O,
     "guard let url = tile.url, seen.insert(url.standardizedFileURL.path).inserted else { return nil }",
     "guard let url = tile.url else { return nil }"),
    ("a relative saved path is kept", O,
     "url = string.hasPrefix(\"/\") ? URL(fileURLWithPath: string) : nil", "url = URL(fileURLWithPath: string)"),
    ("a web URL is a saved app", O,
     "url = URL(string: string).flatMap { $0.isFileURL ? $0 : nil }", "url = URL(string: string)"),
    ("a minimized window wins over one on screen", O,
     "own.first(where: { $0.kind == .window })\n            ?? own.first(where: { $0.kind == .minimized || $0.kind == .offscreen })",
     "own.first(where: { $0.kind == .minimized || $0.kind == .offscreen })\n            ?? own.first(where: { $0.kind == .window })"),
    ("a request may name an app", P,
     "return request.offer == nil && request.id == nil ? request : nil", "return request"),
    ("an open takes any id", P,
     "WindowPickerMessage.isLowercaseUUID(offer), WindowPickerMessage.isLowercaseUUID(id) else { return nil }\n            return request",
     "!offer.isEmpty, !id.isEmpty else { return nil }\n            return request"),
    ("a request is not bounded", P,
     "guard payload.count <= MacDock.maxRequestBytes,", "guard true,"),
    ("a repeated app id is shown", P,
     "WindowPickerMessage.isLowercaseUUID(app.id), seen.insert(app.id).inserted, !name.isEmpty", "WindowPickerMessage.isLowercaseUUID(app.id), !name.isEmpty"),
    ("a nameless app is shown", P,
     "seen.insert(app.id).inserted, !name.isEmpty else { return nil }", "seen.insert(app.id).inserted else { return nil }"),
    ("a bad icon is kept", P,
     "iconPNG: app.iconPNG.flatMap { WindowPickerIcon.png($0) != nil ? $0 : nil }", "iconPNG: app.iconPNG"),
    ("names are not cleaned", P,
     "let name = app.name.pickerBounded(MacDock.maxName).trimmingCharacters(in: .whitespacesAndNewlines)",
     "let name = app.name.trimmingCharacters(in: .whitespacesAndNewlines)"),
    ("too many apps are shown", P,
     "catalog.apps.count <= MacDock.maxApps else { return nil }", "true else { return nil }"),
    ("an unknown order is shown", P,
     "catalog.order == MacDock.liveOrder || catalog.order == MacDock.savedOrder,", "true,"),
    ("a catalog and a result at once", P,
     "(envelope.catalog == nil) != (envelope.result == nil) else { return nil }", "true else { return nil }"),
]

sys.exit(0 if module.mutate("mac-dock", MUTANTS, sys.argv[1]) else 1)
