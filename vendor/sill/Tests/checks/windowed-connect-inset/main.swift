// Windowed iPad connect-screen headings (issue #155): "Your Macs", "Add a Mac" and "Choose a view"
// clear the 64 pt system window-button inset, while the Mac rows, tiles and mode cards keep their
// positions and full screen keeps its centred Mac column. Reads ContentView.swift and
// AddMacCard.swift as source text to check the wiring.
import CoreGraphics
import Foundation

var fails = 0, passes = 0
func check(_ name: String, _ ok: Bool) {
    if ok { passes += 1; print("ok   \(name)") } else { fails += 1; print("FAIL \(name)") }
}
func near(_ a: CGFloat, _ b: CGFloat, _ tolerance: CGFloat = 0.001) -> Bool {
    abs(a - b) <= tolerance
}

let windowButtons = ScopedHeaderLayout.windowButtonsInset
check("the window-button inset is 64 pt", windowButtons == 64)
check("ScopedHeaderLayout's windowed leading inset matches it",
      ScopedHeaderLayout.leadingInset(windowButtons: true) == windowButtons)

// ConnectLayout's column model (AddMacCard.swift). On full screen the column is centred, already
// clear of the buttons; on a windowed iPad only the heading gets the extra leading inset.
func columnWidth(_ width: CGFloat) -> CGFloat {
    max(1, min(width - (width >= 700 ? 80 : 36), 680))
}
func columnX(_ width: CGFloat) -> CGFloat {
    let w = columnWidth(width)
    return DuoPosture.columnX(columnWidth: w, screenWidth: width, fold: .inferred)
}
func headingInset(_ width: CGFloat, windowed: Bool) -> CGFloat {
    guard windowed else { return 0 }
    return max(0, windowButtons - columnX(width))
}

let windowedConnectWidths: [(String, CGFloat)] = [
    ("Slide Over 320", 320),
    ("one-third Split View 341.3", 1024.0 / 3),
    ("one-third Split View 344", 344),
    ("half Split View 678", 678),
    ("narrow window 700", 700),
    ("wide window 760", 760),
    ("wide window 800", 800),
]
for (label, width) in windowedConnectWidths {
    let anchor = columnX(width)
    let inset = headingInset(width, windowed: true)
    check("\(label): the heading clears the window buttons at \(Int(max(anchor, windowButtons))) pt",
          anchor + inset >= windowButtons - 0.001)
    check("\(label): the rows, tiles and cards keep columnX \(Int(anchor)) pt",
          near(anchor, columnX(width)))
    check("\(label): the heading stays inside the column width",
          inset + 1 <= columnWidth(width) + 0.001)
}

// Full screen keeps the centred Mac column and adds nothing.
for (label, width) in [("full screen 1024", CGFloat(1024)), ("full screen 1366", CGFloat(1366))] {
    let anchor = columnX(width)
    check("\(label): the Mac column is still centred at \(Int(anchor)) pt", anchor > windowButtons)
    check("\(label): the heading keeps the centred Mac column",
          headingInset(width, windowed: false) == 0)
}

// Choose a view: the header sits at the 16 pt gutter, so windowed it needs the rest of 64 pt.
let gutter: CGFloat = 16
func chooserExtra(windowed: Bool) -> CGFloat {
    windowed ? max(0, windowButtons - gutter) : 0
}
check("windowed chooser heading adds 48 pt past the 16 pt gutter to reach 64 pt",
      near(gutter + chooserExtra(windowed: true), windowButtons))
check("full-screen chooser heading adds nothing", chooserExtra(windowed: false) == 0)
let chooserWidths: [(String, CGSize, Bool)] = [
    ("Slide Over 320", CGSize(width: 320, height: 700), true),
    ("one-third Split View 341.3", CGSize(width: 1024.0 / 3, height: 1366), true),
    ("half Split View 678", CGSize(width: 678, height: 1366), true),
    ("wide Stage Manager 800", CGSize(width: 800, height: 1366), true),
    ("wide window 900 landscape", CGSize(width: 900, height: 700), true),
    ("full screen 1024", CGSize(width: 1024, height: 1366), false),
]
for (label, room, windowed) in chooserWidths {
    let tiles = ViewerModeTiles(room: room, gutter: gutter, gap: 8, minimumTile: 152,
                                count: 3, regularWidth: true)
    let contentStart = max(0, (room.width - tiles.contentWidth) / 2)
    let extra = chooserExtra(windowed: windowed)
    let leading = contentStart + gutter + extra
    if windowed {
        check("\(label): Choose a view clears the window buttons at \(Int(leading)) pt",
              leading >= windowButtons - 0.001)
    } else {
        check("\(label): full screen Choose a view keeps its \(Int(leading)) pt gutter", leading >= gutter)
    }
    check("\(label): the mode cards keep their \(Int(contentStart + gutter)) pt leading edge",
          near(contentStart + gutter, (room.width - tiles.contentWidth) / 2 + gutter))
}

// MARK: - Source wiring

let contentPath = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "iOSClient/ContentView.swift"
let addMacPath = contentPath.replacingOccurrences(of: "ContentView.swift", with: "AddMacCard.swift")
let content = try String(contentsOfFile: contentPath, encoding: .utf8)
let addMac = try String(contentsOfFile: addMacPath, encoding: .utf8)

let chooser = content.components(separatedBy: "private struct ViewerModeChooser: View {").last ?? ""
let chooserHeader = chooser.components(separatedBy: "private var header: some View {").last?
    .components(separatedBy: "@ViewBuilder private func tileBody").first ?? ""
check("ViewerModeChooser.header checks its own window's coverage on an iOS 26 iPad",
      chooserHeader.contains("UIDevice.current.userInterfaceIdiom == .pad")
      && chooserHeader.contains("!windowCoversScreen")
      && !chooserHeader.contains("connectedScenes")
      && !chooserHeader.contains("keyWindow"))
check("ViewerModeChooser reads its own window coverage with WindowCoverageReader",
      chooser.contains("@State private var windowCoversScreen = true")
      && chooser.contains("WindowCoverageReader(onCoverage: { windowCoversScreen = $0 })"))
check("ViewerModeChooser.header derives its extra leading inset from ScopedHeaderLayout.windowButtonsInset",
      chooserHeader.contains("ScopedHeaderLayout.windowButtonsInset - gutter"))
check("ViewerModeChooser.header pads only the heading leading edge, not the mode cards",
      chooserHeader.contains(".padding(.leading, windowButtonsInset)")
      && !chooserHeader.contains(".padding(.horizontal"))

let connect = content.components(separatedBy: "struct ConnectScreen: View {").last ?? ""
let column = connect.components(separatedBy: "private func column(_ layout: ConnectLayout) -> some View {").last?
    .components(separatedBy: "@ViewBuilder private func rows(_ layout: ConnectLayout)").first ?? ""
check("ConnectScreen.column checks its own window's coverage on an iOS 26 iPad",
      column.contains("UIDevice.current.userInterfaceIdiom == .pad")
      && column.contains("!windowCoversScreen")
      && !column.contains("connectedScenes")
      && !column.contains("keyWindow"))
check("ConnectScreen reads its own window coverage with WindowCoverageReader",
      connect.contains("@State private var windowCoversScreen = true")
      && connect.contains("WindowCoverageReader(onCoverage: { windowCoversScreen = $0 })"))
check("ConnectScreen.column pads only the heading by the remaining window-button inset",
      column.contains("max(0, ScopedHeaderLayout.windowButtonsInset - layout.columnX)")
      && column.contains(".padding(.leading, windowButtonsInset)")
      && column.components(separatedBy: ".padding(.leading, windowButtonsInset)").count == 2)
check("ConnectScreen keeps the column anchored at layout.columnX for the rows, tiles and cards",
      connect.contains("column(layout)")
      && connect.contains(".padding(.leading, layout.columnX)")
      && !column.contains(".padding(.leading, layout.columnX)"))

let connectLayout = addMac.components(separatedBy: "struct ConnectLayout {").last?
    .components(separatedBy: "struct AddMacCard: View {").first ?? ""
check("ConnectLayout.columnX still anchors rows, tiles and cards at DuoPosture.columnX",
      connectLayout.contains("DuoPosture.columnX(columnWidth: columnWidth, screenWidth: size.width, fold: fold)")
      && !connectLayout.contains("ScopedHeaderLayout.windowButtonsInset"))

print("\(passes) passed, \(fails) failed")
if fails != 0 { exit(1) }
