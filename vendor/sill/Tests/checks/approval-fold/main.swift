import CoreGraphics
import Foundation

// The sudo approval sheet on the iPhone Duo (issue 168): in the book and laptop poses the
// comparison and both choices stay together on one DuoPosture.overlayPage page, clear of the active
// fold band, before a session (ContentView's sheet) and during one (StreamScreen's overlay). The
// closed cover has no fold and keeps its single card. The UI files are also read as source text to
// pin the overlay wiring without a VoiceOver modal trait.

var failures = 0
var checks = 0
func check(_ ok: Bool, _ what: @autoclosure () -> String, line: Int = #line) {
    checks += 1
    if !ok {
        failures += 1
        print("FAIL (line \(line)): \(what())")
    }
}

func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
    CGRect(x: x, y: y, width: w, height: h)
}

func clear(_ a: CGRect, _ b: CGRect) -> Bool {
    let overlap = a.intersection(b)
    return overlap.isNull || overlap.isEmpty
}

let book = CGSize(width: 951, height: 669)
let bookFold = rect(455.5, 0, 40, 669)
let laptop = CGSize(width: 669, height: 951)
let laptopFold = rect(0, 455.5, 669, 40)
let coverUpright = CGSize(width: 466, height: 678)
let coverSide = CGSize(width: 678, height: 466)

let bookPosture = DuoPosture(hinge: .partiallyOpen, fold: bookFold)
let laptopPosture = DuoPosture(hinge: .partiallyOpen, fold: laptopFold)
let closedPosture = DuoPosture(hinge: .closed)

struct Case {
    let name: String
    let posture: DuoPosture
    let size: CGSize
    let fold: CGRect?
    let expectedPage: CGRect
}

let cases = [
    Case(name: "book", posture: bookPosture, size: book, fold: bookFold,
         expectedPage: rect(0, 0, bookFold.minX, book.height)),
    Case(name: "laptop", posture: laptopPosture, size: laptop, fold: laptopFold,
         expectedPage: rect(0, laptopFold.maxY, laptop.width, laptop.height - laptopFold.maxY)),
    Case(name: "cover upright", posture: closedPosture, size: coverUpright, fold: nil,
         expectedPage: rect(0, 0, coverUpright.width, coverUpright.height)),
    Case(name: "cover side", posture: closedPosture, size: coverSide, fold: nil,
         expectedPage: rect(0, 0, coverSide.width, coverSide.height)),
]

let gutter = CGFloat(AppShareDesign.Space.lg)
let cardInset = CGFloat(AppShareDesign.Space.xl)

for c in cases {
    let page = c.posture.overlayPage(in: c.size)
    check(page == c.expectedPage, "\(c.name): overlayPage \(page), expected \(c.expectedPage)")

    if let fold = c.fold {
        check(clear(page, fold), "\(c.name): page \(page) crosses active band \(fold)")

        // StreamScreen pads the sheet by the design gutter inside the page. ContentView's sheet
        // uses the page directly. The buttons and comparison live inside the card's own padding.
        let duringSessionCard = page.insetBy(dx: gutter, dy: gutter)
        let beforeSessionCard = page
        for (path, card) in [("during session", duringSessionCard), ("before session", beforeSessionCard)] {
            check(!card.isNull && card.width > 2 * cardInset && card.height > 2 * cardInset,
                  "\(c.name) \(path): card \(card) has room for the prompt")
            check(clear(card, fold), "\(c.name) \(path): card \(card) crosses active band \(fold)")
            let buttons = card.insetBy(dx: cardInset, dy: cardInset)
            check(clear(buttons, fold), "\(c.name) \(path): buttons \(buttons) cross active band \(fold)")
        }
        check(duringSessionCard.minX >= page.minX && duringSessionCard.maxX <= page.maxX
              && duringSessionCard.minY >= page.minY && duringSessionCard.maxY <= page.maxY,
              "\(c.name): during-session card stays inside its one page")
        check(beforeSessionCard.minX >= page.minX && beforeSessionCard.maxX <= page.maxX
              && beforeSessionCard.minY >= page.minY && beforeSessionCard.maxY <= page.maxY,
              "\(c.name): before-session card stays inside its one page")
    } else {
        check(page == rect(0, 0, c.size.width, c.size.height),
              "\(c.name): closed cover keeps one full-screen card")
    }
}

// MARK: - Source wiring

let root = "iOSClient"
let approvalSource = try String(contentsOfFile: "\(root)/ApprovalSheet.swift", encoding: .utf8)
let streamSource = try String(contentsOfFile: "\(root)/StreamScreen.swift", encoding: .utf8)
let contentSource = try String(contentsOfFile: "\(root)/ContentView.swift", encoding: .utf8)

check(approvalSource.contains("DuoPosture.read(geometry, duoEnvironment).overlayPage(in: geometry.size)")
      && approvalSource.contains("override") == false
      && approvalSource.contains(".frame(width: page.width, height: page.height)")
      && approvalSource.contains(".clipped()")
      && approvalSource.contains(".position(x: page.midX, y: page.midY)"),
      "ApprovalSheet confines the prompt and both choices to DuoPosture.overlayPage at its centre")
check(approvalSource.contains("private struct ApprovalPageModifier: ViewModifier")
      && approvalSource.contains("@Environment(\\.duoEnvironment) private var duoEnvironment")
      && approvalSource.contains("func approvalPage() -> some View"),
      "ApprovalSheet exposes the Duo page placement as a view modifier")
check(!approvalSource.contains("accessibilityAddTraits(.isModal)"),
      "the approval page does not add a VoiceOver modal trait")

let streamOverlay = streamSource.components(separatedBy: "if client.approvalPresenterCount > 0, let request = client.phoneApproval {").last?
    .components(separatedBy: ".onChange(of: outsideDockTaps)").first ?? ""
check(streamOverlay.contains("ApprovalSheet(comparison:")
      && streamOverlay.contains(".padding(AppShareDesign.Space.lg)")
      && streamOverlay.contains(".approvalPage()"),
      "StreamScreen's approval overlay uses the Duo page placement")

let contentSheet = contentSource.components(separatedBy: ".sheet(item: phoneApprovalSheet)").last?
    .components(separatedBy: ".fullScreenCover").first ?? ""
check(contentSheet.contains("ApprovalSheet(comparison:")
      && contentSheet.contains(".approvalPage()")
      && contentSheet.contains("Color(hex: AppShareDesign.Neutral.canvas).ignoresSafeArea()"),
      "ContentView's phoneApprovalSheet uses the Duo page placement with the full canvas backdrop")

print("\(checks) checks, \(failures) failed")
if failures != 0 { exit(1) }
