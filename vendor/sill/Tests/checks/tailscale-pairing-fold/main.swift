import CoreGraphics
import Foundation

// Pair over Tailscale on the iPhone Duo (issue 196): the form is an inline connect-screen card,
// placed with ConnectLayout's leading page (book pose) and room above the fold (laptop pose), not a
// system sheet. Its controls fit one page above the fold, and in the laptop pose above the number
// pad; the cover and open flat keep the whole-screen column.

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

// The connect screen's column rules (ConnectLayout in AddMacCard.swift).
struct PairingLayout {
    let size: CGSize
    let fold: FoldInfo

    var leadingPage: CGFloat? { DuoPosture.leadingPage(fold) }
    var columnWidth: CGFloat {
        let width = leadingPage ?? size.width
        return max(1, min(width - (width >= 700 ? 80 : 36), 680))
    }
    var columnX: CGFloat { DuoPosture.columnX(columnWidth: columnWidth, screenWidth: size.width, fold: fold) }
    var sideBySideWidth: CGFloat { max(columnWidth, min(size.width - columnX - 24, 620)) }
    var roomAboveFold: CGFloat? { DuoPosture.roomAboveFold(size, fold) }
    var short: Bool { size.height < 520 || (roomAboveFold ?? .infinity) < 520 }
    var fitsScannerBesideText: Bool { short && sideBySideWidth >= 500 }
}

let gutter = CGFloat(AppShareDesign.Space.lg)
let footerGap = CGFloat(AppShareDesign.Space.xl)
let control = CGFloat(AppShareDesign.MinTarget.ios)
let smallGap = CGFloat(AppShareDesign.Space.sm)
// ConnectScreen's large title ("Pair over Tailscale") and the VStack's 18 pt gap above the card.
let titleHeight: CGFloat = 59

// Book pose: the form sits centred in the leading page, clear of the fold's band.
let bookLayout = PairingLayout(size: book, fold: .known(bookFold))
check(bookLayout.leadingPage == 455.5 && bookLayout.roomAboveFold == nil && !bookLayout.short,
      "book pose exposes the leading page and no room-above-fold scroll")
check(bookLayout.columnX == 18 && bookLayout.columnWidth == 419.5,
      "book pose places the connect column in the leading page, got x \(bookLayout.columnX), width \(bookLayout.columnWidth)")
let bookColumn = rect(bookLayout.columnX, 0, bookLayout.columnWidth, book.height)
check(clear(bookColumn, bookFold), "book pose column \(bookColumn) crosses the active band \(bookFold)")
let bookPage = rect(0, 0, bookFold.minX, book.height)
for (name, cardHeight) in [("scanner", 230 + 2 * gutter), ("code field", 2 * control + 2 * control + 22 + 32 + 4 * smallGap + 2 * gutter)] {
    let card = rect(bookLayout.columnX, gutter + titleHeight, bookLayout.columnWidth, cardHeight)
    check(card.minX >= bookPage.minX && card.maxX <= bookPage.maxX && card.minY >= bookPage.minY && card.maxY <= bookPage.maxY,
          "book pose \(name) card \(card) stays inside the leading page \(bookPage)")
    check(clear(card, bookFold), "book pose \(name) card \(card) crosses the active band \(bookFold)")
}

// Laptop pose: the form stays in the room above the fold, where the number pad does not reach.
let laptopLayout = PairingLayout(size: laptop, fold: .known(laptopFold))
check(laptopLayout.roomAboveFold == 455.5 && laptopLayout.leadingPage == nil && laptopLayout.short
      && laptopLayout.fitsScannerBesideText,
      "laptop pose exposes the top room and the short side-by-side scanner layout")
let laptopPage = rect(0, 0, laptop.width, 455.5)
let scannerCardHeight = 200 + 2 * gutter
let codeCardHeight = 22 + 32 + control + control + control + 4 * smallGap + 2 * gutter
for (name, cardHeight) in [("scanner", scannerCardHeight), ("code field", codeCardHeight)] {
    let columnHeight = gutter + titleHeight + cardHeight
    check(columnHeight <= laptopPage.height - footerGap,
          "laptop pose \(name) column height \(columnHeight) leaves the footer gap above the fold \(laptopPage.height)")
    let card = rect(laptopLayout.columnX, gutter + titleHeight, laptopLayout.columnWidth, cardHeight)
    check(card.minX >= laptopPage.minX && card.maxX <= laptopPage.maxX && card.minY >= 0 && card.maxY <= laptopPage.height,
          "laptop pose \(name) card \(card) stays above the fold \(laptopPage.height)")
    check(clear(card, laptopFold), "laptop pose \(name) card \(card) crosses the active band \(laptopFold)")
    check(card.maxY < 555, "laptop pose \(name) card \(card) overlaps the English number pad's glass")
}

// The closed cover and open flat keep the whole-screen column as before.
for (name, size) in [("cover upright", coverUpright), ("cover side", coverSide)] {
    let layout = PairingLayout(size: size, fold: .known(nil))
    let column = rect(layout.columnX, 0, layout.columnWidth, size.height)
    check(layout.leadingPage == nil && layout.roomAboveFold == nil,
          "\(name) has no fold page or top-room restriction")
    check(column.minX >= 0 && column.maxX <= size.width,
          "\(name) column \(column) stays on the whole cover screen")
}
let flatLayout = PairingLayout(size: book, fold: DuoPosture(hinge: .fullyOpen, fold: bookFold).info(in: book))
check(flatLayout.leadingPage == nil && flatLayout.roomAboveFold == nil && flatLayout.columnWidth == 680,
      "open flat keeps the centered whole-screen column")

// MARK: - Source wiring

let root = "iOSClient"
let embeddedSource = try String(contentsOfFile: "\(root)/EmbeddedNetworkSection.swift", encoding: .utf8)
let contentSource = try String(contentsOfFile: "\(root)/ContentView.swift", encoding: .utf8)
let addMacSource = try String(contentsOfFile: "\(root)/AddMacCard.swift", encoding: .utf8)

check(!embeddedSource.contains(".sheet(") && !embeddedSource.contains(".fullScreenCover(")
      && !embeddedSource.contains("presentationBackground") && !embeddedSource.contains("NavigationStack"),
      "EmbeddedNetworkSection no longer presents the pairing form as a system sheet")
check(!embeddedSource.contains("pairingCompleted") && embeddedSource.contains("@Binding var pairingPeer: EmbeddedNetwork.Peer?"),
      "the pairing peer is lifted into the connect screen column instead of a sheet item")
let form = embeddedSource.components(separatedBy: "struct EmbeddedPairingForm: View {").last ?? ""
check(!embeddedSource.contains("private struct EmbeddedPairingForm"),
      "EmbeddedPairingForm is visible to ConnectScreen in the column")
check(form.contains("let layout: ConnectLayout")
      && form.contains("if layout.fitsScannerBesideText && !typeSize.isAccessibilitySize && scanning")
      && form.contains(".frame(width: 260, height: 200)")
      && form.contains(".frame(height: layout.short ? 200 : 230)"),
      "EmbeddedPairingForm takes ConnectLayout and keeps the scanner compact on a short screen")
check(form.contains(".accessibilityAction(.escape, cancel)")
      && form.contains(".background(EscapeKey(action: cancel))")
      && form.contains("Text(\"Cancel\")") && form.contains("Text(\"Pair\")")
      && form.contains("client.cancelPairing()"),
      "Cancel, Esc and the VoiceOver escape gesture cancel the form")
check(form.contains("client.pairEmbedded(peer, link: scannedLink)")
      && form.contains("client.pairEmbedded(peer, code: code)")
      && form.contains(".onChange(of: client.pairing)")
      && form.contains("if case .paired = phase { paired() }")
      && form.contains(".onChange(of: network.disconnectRevision)"),
      "successful pairing still closes the form and a Tailscale disconnect cancels it")
check(!form.contains("@Environment(\\.dismiss)"),
      "the form closes through its column closures, not a system presentation dismiss")

let connect = contentSource.components(separatedBy: "struct ConnectScreen: View {").last ?? ""
let column = connect.components(separatedBy: "private func column(_ layout: ConnectLayout) -> some View {").last?
    .components(separatedBy: "@ViewBuilder private func rows(_ layout: ConnectLayout)").first ?? ""
let embeddedBranch = column.components(separatedBy: "} else if let peer = embeddedPairingPeer {").last?
    .components(separatedBy: "} else if let pairing = addressCard").first ?? ""
check(embeddedBranch.contains("EmbeddedPairingForm(client: client, layout: layout, peer: peer, close: foldEmbedded, paired:")
      && embeddedBranch.contains(".padding(16)")
      && embeddedBranch.contains(".background(WorkspacePalette.surface"),
      "ConnectScreen places EmbeddedPairingForm as a card in its fold-aware column")
check(connect.contains("if embeddedPairingPeer != nil { return \"Pair over Tailscale\" }")
      && connect.contains("EmbeddedNetworkSection(client: client, pairingPeer: $embeddedPairingPeer)")
      && connect.contains("scrollHeight: layout.roomAboveFold")
      && connect.contains(".padding(.leading, layout.columnX)"),
      "ConnectScreen titles and anchors the form with ConnectLayout's fold page and column")
let foldEmbedded = connect.components(separatedBy: "private func foldEmbedded() {").last?
    .components(separatedBy: "/// The home card's ask ended").first ?? ""
check(foldEmbedded.contains("embeddedPairingPeer = nil") && foldEmbedded.contains("editing = false"),
      "foldEmbedded closes the Pair over Tailscale card and returns the rows")

let connectLayout = addMacSource.components(separatedBy: "struct ConnectLayout {").last?
    .components(separatedBy: "struct AddMacCard: View {").first ?? ""
check(connectLayout.contains("var leadingPage: CGFloat? { DuoPosture.leadingPage(fold) }")
      && connectLayout.contains("var roomAboveFold: CGFloat? { DuoPosture.roomAboveFold(size, fold) }")
      && connectLayout.contains("DuoPosture.columnX(columnWidth: columnWidth, screenWidth: size.width, fold: fold)"),
      "ConnectLayout still carries DuoPosture's leading page, room above the fold and column placement")

print("\(checks) checks, \(failures) failed")
if failures != 0 { exit(1) }
