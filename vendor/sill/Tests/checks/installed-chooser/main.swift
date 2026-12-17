// InstalledChooser: the two asks of the installed-app section and the open reply. Pure wire rules,
// compiled with StreamProtocol's sources as one module.
import Foundation

var fails = 0, passes = 0
func check(_ name: String, _ ok: Bool) {
    if ok { passes += 1; print("ok   \(name)") } else { fails += 1; print("FAIL \(name)") }
    fflush(stdout)
}

let offer = "1f0c2d3e-4a5b-4c6d-8e7f-90a1b2c3d4e5"
let row = "2b1d3e4f-5a6b-4c7d-9e8f-a0b1c2d3e4f5"
let zero = "00000000-0000-0000-0000-000000000000"
func data(_ text: String) -> Data { Data(text.utf8) }
func ask(_ text: String) -> InstalledChooser.Request? { InstalledChooser.parseRequest(data(text)) }
func opened(_ a: InstalledChooser.Request?, _ o: String, _ i: String) -> Bool { a == .open(offer: o, id: i) }

// The installed catalog request: exactly action and allApps true.
check("catalog: the exact two keys", ask(#"{"action":"request","allApps":true}"#) == .catalog)
check("catalog: key order and whitespace do not matter", ask(#"{ "allApps" : true, "action" : "request" }"#) == .catalog)
check("catalog: allApps false is not a catalog request", ask(#"{"action":"request","allApps":false}"#) == nil)
check("catalog: allApps must be there", ask(#"{"action":"request"}"#) == nil)
check("catalog: allApps must be a JSON boolean, not 1", ask(#"{"action":"request","allApps":1}"#) == nil)
check("catalog: no page rides it", ask(#"{"action":"request","allApps":true,"page":0}"#) == nil)
check("catalog: no offer rides it", ask(#"{"action":"request","allApps":true,"offer":"\#(offer)"}"#) == nil)
check("catalog: a null offer is still a key", ask(#"{"action":"request","allApps":true,"offer":null}"#) == nil)
check("catalog: a repeated key is refused", ask(#"{"action":"request","allApps":true,"action":"request"}"#) == nil)
check("catalog: icons and previews do not ride it", ask(#"{"action":"request","allApps":true,"icons":true,"previews":true}"#) == nil)

// The open ask: exactly action, offer and id, both canonical and distinct.
check("open: the exact three keys", opened(ask(#"{"action":"open","offer":"\#(offer)","id":"\#(row)"}"#), offer, row))
check("open: key order does not matter", opened(ask(#"{"id":"\#(row)","offer":"\#(offer)","action":"open"}"#), offer, row))
check("open: no page", ask(#"{"action":"open","offer":"\#(offer)","id":"\#(row)","page":0}"#) == nil)
check("open: no allApps", ask(#"{"action":"open","offer":"\#(offer)","id":"\#(row)","allApps":true}"#) == nil)
check("open: no query or previews", ask(#"{"action":"open","offer":"\#(offer)","id":"\#(row)","query":"","previews":true}"#) == nil)
check("open: id is required", ask(#"{"action":"open","offer":"\#(offer)"}"#) == nil)
check("open: offer is required", ask(#"{"action":"open","id":"\#(row)"}"#) == nil)
check("open: a null id is refused", ask(#"{"action":"open","offer":"\#(offer)","id":null}"#) == nil)
check("open: a numeric id is refused", ask(#"{"action":"open","offer":"\#(offer)","id":7}"#) == nil)
check("open: the row id is not the offer", ask(#"{"action":"open","offer":"\#(offer)","id":"\#(offer)"}"#) == nil)

// A malformed id is refused, whichever side it is on.
let badIDs = ["not-a-uuid", "", offer.uppercased(), zero, "1f0c2d3e4a5b4c6d8e7f90a1b2c3d4e5",
              "1f0c2d3e-4a5b-4c6d-8e7f-90a1b2c3d4e", "1f0c2d3e-4a5b-4c6d-8e7f-90a1b2c3d4e5g",
              "1f0c2d3e-4a5b-4c6d-8e7f-90a1b2c3d4e5 ", " 1f0c2d3e-4a5b-4c6d-8e7f-90a1b2c3d4e5"]
for bad in badIDs {
    check("open: a malformed id (\(bad.isEmpty ? "empty" : bad)) is refused",
          ask(#"{"action":"open","offer":"\#(offer)","id":"\#(bad)"}"#) == nil)
    check("open: a malformed offer is refused", ask(#"{"action":"open","offer":"\#(bad)","id":"\#(row)"}"#) == nil)
}

// Other actions, other shapes and the bounds.
check("unknown action: dropped", ask(#"{"action":"choose","offer":"\#(offer)","id":"\#(row)"}"#) == nil)
check("the generic picker's plain request is not the catalog request", ask(#"{"action":"request"}"#) == nil)
check("not JSON: dropped", ask("open") == nil)
let catalogText = #"{"action":"request","allApps":true}"#
check("over 512 bytes: dropped", ask(catalogText + String(repeating: " ", count: 513)) == nil)
check("exactly 512 bytes: kept",
      ask(catalogText + String(repeating: " ", count: 512 - catalogText.utf8.count)) == .catalog)

// The open reply: opened, already open or could not open, with the Mac's sentence.
func reply(_ result: InstalledChooserReply.Result, note: String? = nil, offer o: String = offer,
           id: String = row) -> Data {
    Wire.encode(InstalledChooserReply(offer: o, id: id, result: result, note: note))
}
check("reply: opened round-trips", InstalledChooserReply.parse(reply(.opened))?.result == .opened)
check("reply: already open round-trips", InstalledChooserReply.parse(reply(.alreadyOpen))?.result == .alreadyOpen)
check("reply: could not open keeps the Mac's sentence",
      InstalledChooserReply.parse(reply(.couldNotOpen, note: "Safari is not installed."))?.note == "Safari is not installed.")
check("reply: the ids come back for correlation",
      InstalledChooserReply.parse(reply(.opened))?.offer == offer && InstalledChooserReply.parse(reply(.opened))?.id == row)
check("reply: the three words",
      Set([InstalledChooserReply.Result.opened, .alreadyOpen, .couldNotOpen].map(\.rawValue)) == ["opened", "alreadyOpen", "couldNotOpen"])
check("reply: an unknown result is dropped", InstalledChooserReply.parse(data(#"{"version":1,"offer":"\#(offer)","id":"\#(row)","result":"done"}"#)) == nil)
check("reply: another version is dropped", InstalledChooserReply.parse(data(#"{"version":2,"offer":"\#(offer)","id":"\#(row)","result":"opened"}"#)) == nil)
check("reply: a malformed id is dropped", InstalledChooserReply.parse(reply(.opened, id: zero)) == nil
      && InstalledChooserReply.parse(reply(.opened, id: row.uppercased())) == nil)
check("reply: an id equal to the offer is dropped", InstalledChooserReply.parse(reply(.opened, id: offer)) == nil)
check("reply: over 512 bytes is dropped",
      InstalledChooserReply.parse(reply(.couldNotOpen, note: String(repeating: "a", count: 600))) == nil)
let longNote = InstalledChooserReply.parse(reply(.couldNotOpen, note: String(repeating: "a", count: 200)))?.note
check("reply: a long note is cut to the bound", longNote != nil && longNote!.unicodeScalars.count <= InstalledChooser.maxNote)

print(fails == 0 ? "ALL PASS (\(passes))" : "\(fails) FAIL, \(passes) pass")
if fails > 0 { exit(1) }
