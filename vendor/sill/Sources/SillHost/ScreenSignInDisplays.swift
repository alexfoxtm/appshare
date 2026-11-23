import CoreGraphics
import os

/// Maps the macOS main display from Quartz desktop coordinates into the Screen Sharing framebuffer.
enum ScreenSignInDisplays {
    private struct Configuration {
        var revision: UInt64 = 0
        var changing = false
    }
    private static let configuration = OSAllocatedUnfairLock(initialState: Configuration())
    private static let observing = CGDisplayRegisterReconfigurationCallback({ _, flags, _ in
        configuration.withLock {
            $0.revision &+= 1
            $0.changing = flags.contains(.beginConfigurationFlag)
        }
    }, nil) == .success

    static var revision: UInt64? {
        guard observing else { return nil }
        return configuration.withLock { $0.changing ? nil : $0.revision }
    }

    struct Layout {
        let main: CGRect
        let others: [CGRect]

        static func current() -> Layout? {
            var count: UInt32 = 0
            guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return nil }
            var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
            guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return nil }
            let mainID = CGMainDisplayID()
            let displays = ids.prefix(Int(count)).filter { CGDisplayMirrorsDisplay($0) == kCGNullDirectDisplay }
            guard displays.contains(mainID) else { return nil }
            return Layout(main: CGDisplayBounds(mainID),
                          others: displays.filter { $0 != mainID }.map { CGDisplayBounds($0) })
        }

        func mainRegion(width: Int, height: Int) -> ScreenSignInScreen.Region? {
            guard (1...ScreenSignInScreen.maxDimension).contains(width),
                  (1...ScreenSignInScreen.maxDimension).contains(height) else { return nil }
            let displays = [main] + others
            guard displays.allSatisfy({ !$0.isEmpty && !$0.isInfinite && $0.minX.isFinite && $0.minY.isFinite
                    && $0.maxX.isFinite && $0.maxY.isFinite }),
                  others.allSatisfy({ main.intersection($0).isEmpty }) else { return nil }
            let desktop = displays.reduce(CGRect.null) { $0.union($1) }
            guard desktop.width.isFinite, desktop.height.isFinite else { return nil }
            let sx = CGFloat(width) / desktop.width, sy = CGFloat(height) / desktop.height
            // ServerInit can be in logical or scaled pixels. An independently packed or differently shaped
            // framebuffer doesn't identify the main display. Allow a single pixel of resize rounding.
            guard abs(desktop.width * sy - CGFloat(width)) <= 1 ||
                  abs(desktop.height * sx - CGFloat(height)) <= 1 else { return nil }
            let x = Int(ceil((main.minX - desktop.minX) / desktop.width * CGFloat(width)))
            let y = Int(ceil((main.minY - desktop.minY) / desktop.height * CGFloat(height)))
            let right = Int(floor((main.maxX - desktop.minX) / desktop.width * CGFloat(width)))
            let bottom = Int(floor((main.maxY - desktop.minY) / desktop.height * CGFloat(height)))
            guard x >= 0, y >= 0, right > x, right <= width, bottom > y, bottom <= height else { return nil }
            return .init(x: x, y: y, width: right - x, height: bottom - y)
        }
    }
}
