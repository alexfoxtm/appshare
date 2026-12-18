// Control Center and Notification Center make the scene inactive while the app stays on screen
// (issue #142). The stream screen's transient gestures still reset when the scene leaves active,
// while the App Windows sheet, Update from your Mac and the inline PickerCardGrid picker stay up
// until a real background. Reads StreamScreen.swift and PickerCardGrid.swift as source text.
import Foundation

var fails = 0, passes = 0
func check(_ name: String, _ ok: Bool) {
    if ok { passes += 1; print("ok   \(name)") } else { fails += 1; print("FAIL \(name)") }
}

/// Returns the brace-balanced block starting at `start`, skipping strings and comments.
func balancedBlock(openBraceAt start: String.Index, in source: String) -> String? {
    var depth = 0
    var i = start
    var inString = false
    var escaped = false
    while i < source.endIndex {
        let c = source[i]
        let next = source.index(after: i)
        if inString {
            if escaped { escaped = false }
            else if c == "\\" { escaped = true }
            else if c == "\"" { inString = false }
            i = next
            continue
        }
        if c == "\"" { inString = true; i = next; continue }
        if c == "/", next < source.endIndex {
            let n = source[next]
            if n == "/" {
                var j = next
                while j < source.endIndex && source[j] != "\n" { j = source.index(after: j) }
                i = j
                continue
            }
            if n == "*" {
                var j = source.index(after: next)
                while j < source.endIndex {
                    let after = source.index(after: j)
                    if source[j] == "*", after < source.endIndex, source[after] == "/" {
                        j = source.index(after: after)
                        break
                    }
                    j = after
                }
                i = j
                continue
            }
        }
        if c == "{" { depth += 1 }
        else if c == "}" {
            depth -= 1
            if depth == 0 { return String(source[start...i]) }
        }
        i = next
    }
    return nil
}

func onChangeBodies(in source: String) -> [String] {
    let marker = ".onChange(of: scenePhase) {"
    var bodies: [String] = []
    var search = source.startIndex
    while let range = source.range(of: marker, range: search..<source.endIndex) {
        let brace = source.index(before: range.upperBound)
        if let body = balancedBlock(openBraceAt: brace, in: source) {
            bodies.append(body)
        }
        search = source.index(after: range.upperBound)
    }
    return bodies
}

func ifBlocks(condition: String, in body: String) -> [String] {
    let needle = "if \(condition) {"
    var blocks: [String] = []
    var search = body.startIndex
    while let range = body.range(of: needle, range: search..<body.endIndex) {
        let brace = body.index(before: range.upperBound)
        if let block = balancedBlock(openBraceAt: brace, in: body) {
            blocks.append(block)
        }
        search = body.index(after: range.upperBound)
    }
    return blocks
}

func compact(_ text: String) -> String { text.filter { !$0.isWhitespace } }

let args = CommandLine.arguments
let streamPath = args.count > 1 ? args[1] : "iOSClient/StreamScreen.swift"
let pickerPath = args.count > 2 ? args[2] : "iOSClient/PickerCardGrid.swift"
let stream = (try? String(contentsOfFile: streamPath, encoding: .utf8)) ?? ""
let picker = (try? String(contentsOfFile: pickerPath, encoding: .utf8)) ?? ""
check("StreamScreen.swift is readable", !stream.isEmpty)
check("PickerCardGrid.swift is readable", !picker.isEmpty)

// MARK: - StreamScreen scene phase

let streamHandlers = onChangeBodies(in: stream)
let sheetHandler = streamHandlers.first { $0.contains("discardPendingReturn()") } ?? ""
check("StreamScreen has its stream scene-phase handler", !sheetHandler.isEmpty)

let nonActive = ifBlocks(condition: "phase != .active", in: sheetHandler)
let gesture = nonActive.first { $0.contains("modifiers = StreamModifiers()") } ?? ""
check("leaving active still cancels the tour handoff", nonActive.contains { $0.contains("cancelTourHandoff()") })
check("leaving active still clears latched modifiers", gesture.contains("modifiers = StreamModifiers()"))
check("leaving active still closes the Aa ruler", gesture.contains("scaleOpen = false"))
check("leaving active still closes the thumbnail menu", gesture.contains("windowMenu = nil"))
check("leaving active still discards the pending return", gesture.contains("overlay.view?.discardPendingReturn()"))
check("leaving active still cancels the floating scrub", gesture.contains("overlay.view?.cancelFloatingScrub()"))
check("leaving active does not dismiss the App Windows sheet", !gesture.contains("windowPickerPresented = false"))
check("leaving active does not dismiss Update from your Mac", !gesture.contains("appleUpdatePresented = false"))

let backgroundBlocks = ifBlocks(condition: "phase == .background", in: sheetHandler)
let background = backgroundBlocks.first { $0.contains("closeMacTerminal") } ?? ""
check("StreamScreen keeps its background branch", !background.isEmpty)
check("background still closes the App Windows sheet", background.contains("windowPickerPresented = false"))
check("background still closes Update from your Mac", background.contains("appleUpdatePresented = false"))
check("background still closes the composer", background.contains("composerTarget = nil"))
check("background still closes the Terminal", background.contains("client.closeMacTerminal(preserveVisibility: true)"))
let pickerDismissals = sheetHandler.components(separatedBy: "windowPickerPresented = false").count - 1
let updateDismissals = sheetHandler.components(separatedBy: "appleUpdatePresented = false").count - 1
check("the App Windows sheet is dismissed only by background",
      pickerDismissals == 1 && background.contains("windowPickerPresented = false"))
check("Update from your Mac is dismissed only by background",
      updateDismissals == 1 && background.contains("appleUpdatePresented = false"))
check("dismissing the App Windows sheet still closes its picker",
      stream.contains(".sheet(isPresented: $windowPickerPresented, onDismiss: {"))
check("dismissing Update from your Mac still dismisses the update",
      stream.contains(".sheet(isPresented: $appleUpdatePresented, onDismiss: client.dismissAppleUpdate)"))

// MARK: - Inline pickers

let gridHandler = onChangeBodies(in: picker).first { $0.contains("closeWindowPicker()") } ?? ""
let grid = compact(gridHandler)
check("PickerCardGrid has its inline scene-phase handler", !gridHandler.isEmpty)
check("PickerCardGrid keeps its inline guard", grid.contains("guardinline"))
check("PickerCardGrid closes its inline picker only on background",
      grid.contains("guardinline,phase==.backgroundelse{return}")
      && grid.contains("client.closeWindowPicker()")
      && !grid.contains("phase!=.active")
      && !grid.contains("phase==.inactive"))

let scopedHandler = streamHandlers.first { $0.contains("closeWindowPicker()") } ?? ""
check("ScopedWindowPicker has its inline scene-phase handler", !scopedHandler.isEmpty)
let scopedBackground = ifBlocks(condition: "phase == .background", in: scopedHandler)
check("ScopedWindowPicker closes its inline picker only on background",
      scopedBackground.contains { $0.contains("client.closeWindowPicker()") }
      && !compact(scopedHandler).contains("phase!=.active"))

print("\(passes) passed, \(fails) failed")
if fails != 0 { exit(1) }
