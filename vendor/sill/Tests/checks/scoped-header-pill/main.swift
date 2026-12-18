// ScopedHeaderLayout (iOSClient/ScopedHeaderLayout.swift): the windowed iPad header keeps the
// 64 pt system window-button inset on the leading edge, uses the ordinary 12 pt margin on the
// trailing edge (and both edges on full screen), and switches the session pill to its compact
// metrics on narrow windows so Disconnect and the collapse handle stay inside the trailing edge
// (issue #141). Also reads StreamScreen.swift and PillSessionMenu.swift to check the wiring.
import CoreGraphics
import Foundation

var fails = 0, passes = 0
func check(_ name: String, _ ok: Bool) {
    if ok { passes += 1; print("ok   \(name)") } else { fails += 1; print("FAIL \(name)") }
}
func near(_ a: CGFloat, _ b: CGFloat, _ tolerance: CGFloat = 0.001) -> Bool {
    abs(a - b) <= tolerance
}
func nameLimit(for width: CGFloat) -> CGFloat {
    if width < 520 { return 96 }
    if width < 760 { return 150 }
    return 260
}

// MARK: - Insets

check("windowed iPad leading inset reserves 64 pt for the system window buttons",
      ScopedHeaderLayout.leadingInset(windowButtons: true) == 64)
check("full screen keeps the 12 pt inset",
      ScopedHeaderLayout.leadingInset(windowButtons: false) == 12)

// MARK: - Widths

struct Case {
    let name: String
    let width: CGFloat
    let windowButtons: Bool
    let compact: Bool
    let showsTitle: Bool
}
let cases = [
    Case(name: "Slide Over 320", width: 320, windowButtons: true, compact: true, showsTitle: false),
    Case(name: "one-third Split View 341.3", width: 1024.0 / 3, windowButtons: true, compact: true, showsTitle: true),
    Case(name: "one-third Split View 344", width: 344, windowButtons: true, compact: true, showsTitle: true),
    Case(name: "narrow window 360", width: 360, windowButtons: true, compact: true, showsTitle: true),
    Case(name: "windowed wide 700", width: 700, windowButtons: true, compact: false, showsTitle: true),
    Case(name: "full screen 1024", width: 1024, windowButtons: false, compact: false, showsTitle: true),
    Case(name: "full screen 1366", width: 1366, windowButtons: false, compact: false, showsTitle: true),
]

for c in cases {
    let leading = ScopedHeaderLayout.leadingInset(windowButtons: c.windowButtons)
    let layout = ScopedHeaderLayout(barWidth: c.width, systemLeadingInset: leading)
    let label = c.name

    check("\(label): uses the leading window-button inset \(Int(leading)) pt",
          near(layout.leadingInset, leading))
    check("\(label): trailing inset is 12 pt", near(layout.trailingInset, 12))
    check("\(label): compact is \(c.compact)", layout.compact == c.compact)
    check("\(label): title is \(c.showsTitle ? "shown" : "omitted")",
          layout.showsTitle == c.showsTitle)
    check("\(label): the stream pill fits inside the header's content width",
          layout.streamPillFixedWidth <= layout.availableWidth + 0.001)

    let titleLimit = layout.streamTitleLimit(nameLimit: nameLimit(for: c.width))
    check("\(label): the title limit stays inside the content width",
          titleLimit >= 0
          && layout.streamPillFixedWidth + titleLimit <= layout.availableWidth + 0.001)

    // Place the children as ScopedWindowHeader.streamPill does: outer padding, then the identity
    // (icon and, when shown, the title), two dividers, four buttons and the collapse handle,
    // with itemSpacing between each.
    let identity = layout.identityIconWidth
        + (layout.showsTitle ? layout.iconSpacing + titleLimit : 0)
    let widths: [CGFloat] = [
        identity,
        layout.dividerWidth,
        layout.buttonSide, // keyboard
        layout.buttonSide, // switch window
        layout.buttonSide, // session menu
        layout.dividerWidth,
        layout.buttonSide, // Disconnect
        layout.collapseSide, // collapse handle
    ]
    let bounds = layout.streamPillBounds(titleWidth: titleLimit)
    var x = bounds.minX + layout.outerPadding
    var rightEdges: [CGFloat] = []
    for (i, width) in widths.enumerated() {
        if i > 0 { x += layout.itemSpacing }
        x += width
        rightEdges.append(x)
    }
    let disconnectRight = rightEdges[6]
    let collapseRight = rightEdges[7]
    let trailingEdge = c.width - layout.trailingInset

    check("\(label): the pill clears the window buttons on the leading edge",
          bounds.minX >= layout.leadingInset - 0.001)
    check("\(label): Disconnect ends inside the trailing edge",
          disconnectRight <= trailingEdge + 0.001)
    check("\(label): the collapse handle ends inside the trailing edge",
          collapseRight <= trailingEdge + 0.001)
    check("\(label): the whole pill ends inside the trailing edge",
          bounds.maxX <= c.width - layout.trailingInset + 0.001)

    check("\(label): the picker pill fits inside the content width",
          layout.pickerPillFixedWidth <= layout.availableWidth + 0.001)
    let pickerTitle = layout.pickerTitleLimit(nameLimit: nameLimit(for: c.width))
    check("\(label): the picker title stays inside the content width",
          pickerTitle >= 0
          && layout.pickerPillFixedWidth + pickerTitle <= layout.availableWidth + 0.001)
}

// The concrete windows the issue names.
let slideOver = ScopedHeaderLayout(barWidth: 320, systemLeadingInset: 64)
check("Slide Over: the compact pill uses 238 pt, leaving 6 pt in its 244 pt content area",
      near(slideOver.streamPillFixedWidth, 238) && near(slideOver.availableWidth, 244))
let oneThird = ScopedHeaderLayout(barWidth: 344, systemLeadingInset: 64)
check("one-third Split View: the compact pill fits its 268 pt content area with a title",
      near(oneThird.availableWidth, 268)
      && oneThird.streamPillFixedWidth <= oneThird.availableWidth
      && oneThird.streamTitleLimit(nameLimit: 96) >= 0)
let wide = ScopedHeaderLayout(barWidth: 700, systemLeadingInset: 64)
check("wide window: keeps the 64 pt leading inset and regular 42 pt buttons",
      near(wide.leadingInset, 64) && !wide.compact && near(wide.buttonSide, 42))
let fullScreen = ScopedHeaderLayout(barWidth: 1366, systemLeadingInset: 12)
check("full screen: 12 pt on both sides and the regular pill",
      near(fullScreen.leadingInset, 12) && near(fullScreen.trailingInset, 12)
      && !fullScreen.compact && near(fullScreen.buttonSide, 42))

// MARK: - Source wiring

let streamPath = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "iOSClient/StreamScreen.swift"
let stream = try String(contentsOfFile: streamPath, encoding: .utf8)
check("StreamScreen no longer applies the leading inset to both sides with padding(.horizontal, ...)",
      !stream.contains(".padding(.horizontal, max(12, leadingInset))"))
let header = stream.components(separatedBy: "struct ScopedWindowHeader: View {").last ?? ""
check("ScopedWindowHeader builds ScopedHeaderLayout from the bar width and leading inset",
      header.contains("ScopedHeaderLayout(barWidth: barWidth, systemLeadingInset: leadingInset)"))
check("ScopedWindowHeader pads leading and trailing insets separately",
      header.contains(".padding(.leading, layout.leadingInset)")
      && header.contains(".padding(.trailing, layout.trailingInset)"))
check("the stream pill uses the layout's spacing, padding, buttons and collapse handle",
      header.contains("HStack(spacing: layout.itemSpacing)")
      && header.contains(".padding(layout.outerPadding)")
      && header.contains(".frame(width: layout.buttonSide, height: layout.buttonSide)")
      && header.contains(".frame(width: layout.collapseSide, height: layout.collapseSide)")
      && header.contains("side: layout.buttonSide"))
check("the header uses the layout's title and picker limits",
      header.contains("layout.streamTitleLimit(nameLimit: nameLimit)")
      && header.contains("layout.pickerTitleLimit(nameLimit: nameLimit)"))

let menuPath = streamPath.replacingOccurrences(of: "StreamScreen.swift", with: "PillSessionMenu.swift")
if FileManager.default.fileExists(atPath: menuPath) {
    let menu = try String(contentsOfFile: menuPath, encoding: .utf8)
    check("the session menu button accepts the compact side",
          menu.contains("let side: CGFloat") && menu.contains(".frame(width: side, height: side)"))
}

print("\(passes) passed, \(fails) failed")
if fails != 0 { exit(1) }
