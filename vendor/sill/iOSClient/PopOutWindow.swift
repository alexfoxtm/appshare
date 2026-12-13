import AVFoundation
import CoreMedia
import CoreVideo
import QuartzCore
import StreamProtocol
import SwiftUI
import UIKit

// The pop-out: a second system window (iPad windowing, a Mac) that shows the picture a viewer window
// already has. It asks the Mac for nothing (no second stream, no display of its own), takes no input,
// and reads the viewer's display layer back once a screen refresh. Its rules are in PopOutPolicy.swift.

/// A viewer's picture as the pop-out reads it: the display layer that shows it, nil while that viewer
/// has no session. Called on the main thread, once a refresh.
typealias PopOutPictureSource = () -> AVSampleBufferDisplayLayer?

/// Opens the pop-out, and tells a fresh window whether it is one. Main thread.
enum PopOutWindow {
    /// The system makes windows on request (iPad, a Mac), and gives back the picture a display layer
    /// shows (iOS 17.4).
    static var supported: Bool {
        guard #available(iOS 17.4, *) else { return false }
        return UIApplication.shared.supportsMultipleScenes
    }

    /// The activation's type. The activity names the ask its new window answers (PopOutRequests).
    static let activityType = "dev.appshare.popout-picture"
    /// How long a fresh window that may be a pop-out waits for its activation before it is an ordinary
    /// viewer: the system hands the activation over as the window connects, well inside this.
    static let activityWait: TimeInterval = 1.5
    private static let askKey = "ask"

    private static var requests = PopOutRequests<PopOutPictureSource>()

    /// Asks the system for a new window beside `scene` that shows `source`'s picture. The ask's id goes
    /// to the new window in the activation, so the window answers this ask and no other.
    static func open(beside scene: UIWindowScene?, source: @escaping PopOutPictureSource) {
        guard supported else { return }
        let id = requests.request(source: source, now: ProcessInfo.processInfo.systemUptime)
        let activity = NSUserActivity(activityType: activityType)
        activity.userInfo = [askKey: NSNumber(value: id)]
        let options = UIScene.ActivationRequestOptions()
        options.requestingScene = scene
        UIApplication.shared.requestSceneSessionActivation(nil, userActivity: activity, options: options) { error in
            DispatchQueue.main.async {
                print("popout: no window: \(error.localizedDescription)")
                requests.failed(id)
            }
        }
    }

    /// Whether some ask is still waiting for its window.
    static var askWaiting: Bool {
        requests.hasPending(now: ProcessInfo.processInfo.systemUptime)
    }

    /// A fresh window's activation: the picture its ask was made for, or nil when the activation names no
    /// ask that is still waiting. Each ask answers one window, once.
    static func claim(_ activity: NSUserActivity) -> PopOutPictureSource? {
        guard activity.activityType == activityType,
              let id = (activity.userInfo?[askKey] as? NSNumber)?.uint64Value else { return nil }
        return requests.claim(id: id, now: ProcessInfo.processInfo.systemUptime)
    }
}

/// A window's answer, made once for the life of its root view (a `@StateObject`'s value is made once per
/// view, never again when SwiftUI remakes the view's struct). A window made while an ask is waiting starts
/// undecided, and the activation that made it (`adopt`) settles it; one the system made for any other
/// reason carries no ask, so it gives up and is an ordinary viewer.
final class PopOutClaim: ObservableObject {
    enum Root {
        case viewer
        case undecided
        case popOut(PopOutPictureSource)
    }

    @Published private(set) var root: Root

    init() {
        switch PopOutRootStart.of(askWaiting: PopOutWindow.askWaiting) {
        case .viewer:
            root = .viewer
        case .undecided:
            root = .undecided
            DispatchQueue.main.asyncAfter(deadline: .now() + PopOutWindow.activityWait) { [weak self] in
                self?.giveUp()
            }
        }
    }

    /// The activation of a pop-out type reached this window.
    func adopt(_ activity: NSUserActivity) {
        guard case .undecided = root else { return }
        if let source = PopOutWindow.claim(activity) { root = .popOut(source) } else { root = .viewer }
    }

    private func giveUp() {
        if case .undecided = root { root = .viewer }
    }
}

/// The pop-out window's whole screen.
struct PopOutScreen: View {
    let source: PopOutPictureSource
    @State private var shown = PopOutShown.waiting
    @State private var handle = PopOutPictureHandle()

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            PopOutPicture(source: source, handle: handle, shown: $shown).ignoresSafeArea()
            if shown != .picture { status }
        }
        .preferredColorScheme(ViewerTheme.shared.preferredColorScheme)
    }

    @ViewBuilder private var status: some View {
        VStack(spacing: AppShareDesign.Space.md) {
            if shown == .waiting {
                ProgressView()
                Text("Waiting for the picture…").font(.headline)
            } else {
                Text("No picture").font(.headline)
                Text("The window that opened this one is no longer connected to a Mac.")
                    .font(.subheadline).foregroundStyle(Palette.muted).multilineTextAlignment(.center)
                Button("Close Window", systemImage: "xmark.circle") { handle.closeWindow() }
                    .buttonStyle(.bordered)
                    .frame(minHeight: AppShareDesign.MinTarget.ios)
            }
        }
        .foregroundStyle(Palette.text)
        .padding(AppShareDesign.Space.lg)
    }
}

/// The pop-out's own view, for what only it can reach: its window's scene.
final class PopOutPictureHandle {
    fileprivate weak var view: PopOutPictureView?

    func closeWindow() {
        guard let session = view?.window?.windowScene?.session else { return }
        UIApplication.shared.requestSceneSessionDestruction(session, options: nil) { error in
            print("popout: the window did not close: \(error.localizedDescription)")
        }
    }
}

private struct PopOutPicture: UIViewRepresentable {
    let source: PopOutPictureSource
    let handle: PopOutPictureHandle
    @Binding var shown: PopOutShown

    func makeUIView(context: Context) -> PopOutPictureView {
        let view = PopOutPictureView()
        handle.view = view
        return view
    }

    func updateUIView(_ view: PopOutPictureView, context: Context) {
        view.source = source
        let binding = $shown
        view.onShown = { if binding.wrappedValue != $0 { binding.wrappedValue = $0 } }
    }

    static func dismantleUIView(_ view: PopOutPictureView, coordinator: ()) { view.stop() }
}

/// Its own display layer, fed the viewer's displayed picture each refresh while it is in a window: the
/// same decoded image, never decoded twice. A viewer that removes its picture (a locked Mac) removes it
/// here too, on the next refresh.
private final class PopOutPictureView: UIView {
    override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }
    private var displayLayer: AVSampleBufferDisplayLayer { layer as! AVSampleBufferDisplayLayer }

    var source: PopOutPictureSource?
    var onShown: ((PopOutShown) -> Void)?
    private var link: CADisplayLink?
    private var shownBuffer: CVPixelBuffer?
    private var format: CMVideoFormatDescription?
    private var reported: PopOutShown?

    init() {
        super.init(frame: .zero)
        backgroundColor = .black
        displayLayer.videoGravity = .resizeAspect
        isAccessibilityElement = true
        accessibilityLabel = "Mac picture"
        accessibilityTraits = .image
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    deinit { link?.invalidate() }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else { stop(); return }
        window?.windowScene?.title = "AppShare Pop-Out"
        guard link == nil else { return }
        let link = CADisplayLink(target: Tick(self), selector: #selector(Tick.fire))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        self.link = link
        refresh()
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    fileprivate func refresh() {
        guard let layer = source?() else {
            clear()
            report(.of(sourceLive: false, hasPicture: false))
            return
        }
        var current: CVPixelBuffer?
        if #available(iOS 17.4, *) { current = layer.sampleBufferRenderer.displayedPixelBuffer() }
        if current == nil {
            clear()
        } else if PopOutFrames.isNew(current, after: shownBuffer), let current, show(current) {
            shownBuffer = current
        }
        report(.of(sourceLive: true, hasPicture: shownBuffer != nil))
    }

    private func report(_ shown: PopOutShown) {
        guard shown != reported else { return }
        reported = shown
        onShown?(shown)
    }

    private func clear() {
        guard shownBuffer != nil else { return }
        shownBuffer = nil
        displayLayer.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
    }

    private func show(_ buffer: CVPixelBuffer) -> Bool {
        if format.map({ !CMVideoFormatDescriptionMatchesImageBuffer($0, imageBuffer: buffer) }) ?? true {
            var made: CMVideoFormatDescription?
            guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: buffer,
                                                               formatDescriptionOut: &made) == noErr,
                  let made else { return false }
            format = made
        }
        guard let format else { return false }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
                                        decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: buffer, formatDescription: format,
                                                       sampleTiming: &timing, sampleBufferOut: &sample) == noErr,
              let sample else { return false }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as NSArray?,
           let first = attachments.firstObject as? NSMutableDictionary {
            first[kCMSampleAttachmentKey_DisplayImmediately as String] = true
        }
        let renderer = displayLayer.sampleBufferRenderer
        if renderer.status == .failed || renderer.requiresFlushToResumeDecoding { renderer.flush() }
        renderer.enqueue(sample)
        return true
    }

    /// The display link's target, which holds the view weakly: a link retains its target.
    private final class Tick: NSObject {
        weak var view: PopOutPictureView?
        init(_ view: PopOutPictureView) { self.view = view }
        @objc func fire() { view?.refresh() }
    }
}
