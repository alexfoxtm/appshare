import SwiftUI
import StreamProtocol

// Small line icons drawn as shapes. The kit never uses a symbol image or an icon font: each glyph
// is a Path in a 24 x 24 design space, scaled to its frame and stroked with round caps.

/// The line glyphs the kit draws.
public enum KitIconKind: String, CaseIterable, Sendable {
    case check, chevronDown, chevronUp, chevronLeft, chevronRight
    case xmark, plus, minus, search
    case info, warning, error, checkCircle
    case lock, link, copy, trash, gear
    case play, pause, stop, mic, speaker
    case folder, document, wifi
    case eye, eyeSlash, clock, person, mac
    case more, arrowRight, refresh, download, upload
}

/// A glyph as a stroked path.
public struct KitIconShape: Shape {
    public let kind: KitIconKind

    public init(_ kind: KitIconKind) {
        self.kind = kind
    }

    public func path(in rect: CGRect) -> Path {
        let s = Scaler(rect)
        var path = Path()

        func line(_ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat) {
            path.move(to: s.p(x1, y1))
            path.addLine(to: s.p(x2, y2))
        }
        func poly(_ points: [(CGFloat, CGFloat)], closed: Bool = false) {
            guard let first = points.first else { return }
            path.move(to: s.p(first.0, first.1))
            for point in points.dropFirst() { path.addLine(to: s.p(point.0, point.1)) }
            if closed { path.closeSubpath() }
        }
        func circle(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat) {
            path.addEllipse(in: s.rect(cx - r, cy - r, r * 2, r * 2))
        }
        func roundedRect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) {
            path.addRoundedRect(in: s.rect(x, y, w, h), cornerSize: s.size(2, 2))
        }

        switch kind {
        case .check:
            poly([(4, 12.5), (9.5, 18), (20, 6.5)])
        case .chevronDown:
            poly([(6, 9), (12, 15), (18, 9)])
        case .chevronUp:
            poly([(6, 15), (12, 9), (18, 15)])
        case .chevronLeft:
            poly([(15, 4.5), (8.5, 12), (15, 19.5)])
        case .chevronRight:
            poly([(9, 4.5), (15.5, 12), (9, 19.5)])
        case .xmark:
            line(6, 6, 18, 18)
            line(18, 6, 6, 18)
        case .plus:
            line(12, 5, 12, 19)
            line(5, 12, 19, 12)
        case .minus:
            line(5, 12, 19, 12)
        case .search:
            circle(10.5, 10.5, 6)
            line(15, 15, 20, 20)
        case .info:
            circle(12, 12, 9)
            line(12, 11, 12, 17)
            line(12, 7.6, 12, 7.7)
        case .warning:
            poly([(12, 3.5), (21.5, 20.5), (2.5, 20.5)], closed: true)
            line(12, 9.5, 12, 14)
            line(12, 17, 12, 17.1)
        case .error:
            circle(12, 12, 9)
            line(12, 7, 12, 13)
            line(12, 16.5, 12, 16.6)
        case .checkCircle:
            circle(12, 12, 9)
            poly([(7.5, 12.2), (10.8, 15.5), (16.8, 8.8)])
        case .lock:
            roundedRect(5, 10.5, 14, 10.5)
            path.move(to: s.p(8.5, 10.5))
            path.addLine(to: s.p(8.5, 7.5))
            path.addArc(center: s.p(12, 7.5), radius: s.size(3.5, 3.5).width,
                        startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
            path.addLine(to: s.p(15.5, 10.5))
        case .link:
            path.move(to: s.p(10, 14))
            path.addLine(to: s.p(14, 10))
            path.move(to: s.p(8, 12))
            path.addArc(center: s.p(9, 9), radius: s.size(4, 4).width,
                        startAngle: .degrees(135), endAngle: .degrees(45), clockwise: false)
            path.move(to: s.p(16, 12))
            path.addArc(center: s.p(15, 15), radius: s.size(4, 4).width,
                        startAngle: .degrees(-45), endAngle: .degrees(-135), clockwise: false)
        case .copy:
            roundedRect(8, 8, 11, 12)
            path.move(to: s.p(16, 8))
            path.addLine(to: s.p(16, 5))
            path.addLine(to: s.p(5, 5))
            path.addLine(to: s.p(5, 16))
            path.addLine(to: s.p(8, 16))
        case .trash:
            line(4, 7, 20, 7)
            line(9.5, 7, 9.5, 4.5)
            line(14.5, 7, 14.5, 4.5)
            line(9.5, 4.5, 14.5, 4.5)
            poly([(6, 7), (7, 20.5), (17, 20.5), (18, 7)])
            line(10, 11, 10, 17)
            line(14, 11, 14, 17)
        case .gear:
            circle(12, 12, 3.5)
            for index in 0..<8 {
                let angle = Double(index) * .pi / 4
                let inner = 7.0, outer = 9.5
                line(CGFloat(12 + cos(angle) * inner), CGFloat(12 + sin(angle) * inner),
                     CGFloat(12 + cos(angle) * outer), CGFloat(12 + sin(angle) * outer))
            }
        case .play:
            poly([(8, 5), (19, 12), (8, 19)], closed: true)
        case .pause:
            line(9, 5, 9, 19)
            line(15, 5, 15, 19)
        case .stop:
            roundedRect(6, 6, 12, 12)
        case .mic:
            path.addRoundedRect(in: s.rect(9, 3.5, 6, 11), cornerSize: s.size(3, 3))
            path.move(to: s.p(6, 11.5))
            path.addArc(center: s.p(12, 11.5), radius: s.size(6, 6).width,
                        startAngle: .degrees(180), endAngle: .degrees(0), clockwise: true)
            line(12, 17.5, 12, 21)
            line(8.5, 21, 15.5, 21)
        case .speaker:
            poly([(4, 9.5), (8, 9.5), (13, 5), (13, 19), (8, 14.5), (4, 14.5)], closed: true)
            path.move(to: s.p(16, 8.5))
            path.addQuadCurve(to: s.p(16, 15.5), control: s.p(19, 12))
        case .folder:
            poly([(3, 6.5), (9.5, 6.5), (11.5, 9), (21, 9), (21, 19), (3, 19)], closed: true)
        case .document:
            poly([(6, 3.5), (14.5, 3.5), (18.5, 7.5), (18.5, 20.5), (6, 20.5)], closed: true)
            poly([(14, 4), (14, 8), (18, 8)])
            line(9, 12, 15.5, 12)
            line(9, 15.5, 15.5, 15.5)
        case .wifi:
            path.move(to: s.p(4, 9.5))
            path.addQuadCurve(to: s.p(20, 9.5), control: s.p(12, 2.5))
            path.move(to: s.p(7.5, 13))
            path.addQuadCurve(to: s.p(16.5, 13), control: s.p(12, 8.5))
            path.move(to: s.p(10.5, 16.5))
            path.addQuadCurve(to: s.p(13.5, 16.5), control: s.p(12, 14.5))
            line(12, 19.5, 12, 19.6)
        case .eye:
            path.move(to: s.p(2.5, 12))
            path.addQuadCurve(to: s.p(21.5, 12), control: s.p(12, 3))
            path.addQuadCurve(to: s.p(2.5, 12), control: s.p(12, 21))
            circle(12, 12, 3.2)
        case .eyeSlash:
            path.move(to: s.p(2.5, 12))
            path.addQuadCurve(to: s.p(21.5, 12), control: s.p(12, 3))
            path.addQuadCurve(to: s.p(2.5, 12), control: s.p(12, 21))
            circle(12, 12, 3.2)
            line(4, 4, 20, 20)
        case .clock:
            circle(12, 12, 9)
            line(12, 6.5, 12, 12)
            line(12, 12, 16, 14)
        case .person:
            circle(12, 8, 4)
            path.move(to: s.p(4.5, 20.5))
            path.addQuadCurve(to: s.p(19.5, 20.5), control: s.p(12, 12))
        case .mac:
            roundedRect(3, 4.5, 18, 13)
            line(2, 20, 22, 20)
            line(9.5, 17.5, 9.5, 20)
            line(14.5, 17.5, 14.5, 20)
        case .more:
            line(6, 12, 6.1, 12)
            line(12, 12, 12.1, 12)
            line(18, 12, 18.1, 12)
        case .arrowRight:
            line(4, 12, 20, 12)
            poly([(14, 6), (20, 12), (14, 18)])
        case .refresh:
            path.addArc(center: s.p(12, 12), radius: s.size(8, 8).width,
                        startAngle: .degrees(-40), endAngle: .degrees(250), clockwise: false)
            poly([(18.5, 3.5), (18.8, 9), (13.5, 8)])
        case .download:
            line(12, 3.5, 12, 15.5)
            poly([(7, 10.5), (12, 15.5), (17, 10.5)])
            line(4, 20.5, 20, 20.5)
        case .upload:
            line(12, 15.5, 12, 3.5)
            poly([(7, 8.5), (12, 3.5), (17, 8.5)])
            line(4, 20.5, 20, 20.5)
        }
        return path
    }
}

/// A drawn glyph at a token-friendly size.
public struct KitIcon: View {
    public let kind: KitIconKind
    public var size: Double
    public var role: KitColorRole

    public init(_ kind: KitIconKind, size: Double = AppShareDesign.Component.Icon.md, role: KitColorRole = KitTokens.fgSecondary) {
        self.kind = kind
        self.size = size
        self.role = role
    }

    public var body: some View {
        KitIconShape(kind)
            .stroke(role.color,
                    style: StrokeStyle(lineWidth: max(KitMetrics.hairline, size / 14),
                                       lineCap: .round, lineJoin: .round))
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// Maps the 24 x 24 design space onto the drawn rect.
private struct Scaler {
    let rect: CGRect

    init(_ rect: CGRect) { self.rect = rect }

    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: rect.minX + x / 24 * rect.width,
                y: rect.minY + y / 24 * rect.height)
    }

    func size(_ width: CGFloat, _ height: CGFloat) -> CGSize {
        CGSize(width: width / 24 * rect.width, height: height / 24 * rect.height)
    }

    func rect(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
        CGRect(origin: p(x, y), size: size(width, height))
    }
}
