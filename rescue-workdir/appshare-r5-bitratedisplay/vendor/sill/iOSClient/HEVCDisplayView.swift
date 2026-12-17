import UIKit
import AVFoundation
import Combine
import CoreMedia
import SwiftUI
import StreamProtocol

/// A UIView with an AVSampleBufferDisplayLayer, which decodes HEVC in hardware itself.
/// A zoomed PiP session can feed this same layer composited pixel buffers.
final class HEVCDisplayView: UIView {
    private let displayLayer = AVSampleBufferDisplayLayer()
    /// Applies the user's affine pinch/pan zoom above `picture` without cancelling or changing
    /// `picture`'s running refit animation curve.
    private let zoomView = UIView()
    /// The video moves and scales within the pane. The cursor lives above it at device size.
    private let picture = UIView()
    private var pictureLayer: CALayer { picture.layer }
    /// The video layer itself, for Picture in Picture's content source (PictureInPicture): the PiP window
    /// shows its samples. Inline overlays are separate layers.
    var sampleBufferLayer: AVSampleBufferDisplayLayer { displayLayer }

    private var formatDescription: CMVideoFormatDescription?
    private var waitingForKeyframe = true
    private var replacingScopedPicture = false
    private var scopedFormatChanged = false
    private var lastParameterSets: Data?
    private var pendingFormatSize: CGSize?
    private var lastEnqueuedSize: CGSize?
    private var replacementRecovery: DispatchWorkItem?
    private var preservesImageAtFormatChange = false
    /// Owned exclusively by `activeRenderQueue`: gates replacement batches and generation tokens
    /// so every `displayLayer` enqueue and flush is strictly serialized on one queue.
    private var sampleGate = StreamFit.SampleGate<CMSampleBuffer>()
    /// Guards the current generation and the generation whose size main has accepted.
    private let generationLock = NSLock()
    private var latestGeneration = StreamFit.SampleGate<CMSampleBuffer>.Generation()
    private var reportedGeneration: StreamFit.SampleGate<CMSampleBuffer>.Generation?
    private let fallbackRenderQueue = DispatchQueue(label: "sill.display.render", qos: .userInteractive)
    private var activeRenderQueue: DispatchQueue { renderQueue ?? fallbackRenderQueue }
    private static let replacementRecoveryDelay: Double = 1.0
    /// Picture in Picture paused (PictureInPicturePolicy.frozen): no frame goes onto the layer, which keeps
    /// the last one it showed, until it plays again (`setFrozen`). On `renderQueue`.
    private var frozen = false
    /// Render-queue state, retired together with the accepted grant and format.
    private var pipFrame: PictureInPictureFrame?
    private var pipSource: PiPPictureOwner?
    private var pipSourceHasKeyframe = false
    private var pipSourceRevision: UInt64 = 0    // published under generationLock
    private var foregroundCrop: (generation: StreamFit.SampleGate<CMSampleBuffer>.Generation, sourceRevision: UInt64, rect: CGRect)?
    /// Main-thread cursor subscription for the crop frozen at PiP entry.
    private var pipGeneration: StreamFit.SampleGate<CMSampleBuffer>.Generation?
    private var cursorShape: StreamClient.CursorShape?

    /// The streamed frame's pixel size, reported on main when the new format's first frame is enqueued.
    /// Input needs it: touches are normalized against the video, not against this view.
    var onVideoSize: ((CGSize) -> Void)?
    /// The same event, fired on main right after `onVideoSize`. `StreamClient` owns `onVideoSize`
    /// (it feeds `videoSize`); `StreamView` owns this one and tells the client's pointer on it
    /// (`StreamClient.pointerFrameChanged`). Two hooks instead of a chain, so re-hosting after a
    /// rotation cannot stack closures.
    var onVideoSizeForPointer: ((CGSize) -> Void)?
    /// The queue `apply` and `enqueue` run on (the client's network queue): the layer's own
    /// notifications, which come on whatever thread AVFoundation posts them, are looked at there.
    var renderQueue: DispatchQueue?
    /// The picture was interrupted: the layer was flushed and waits for a keyframe (`checkLayer`),
    /// which a still window on the Mac never sends by itself. The client asks for one
    /// (KeyframeRecovery). On `renderQueue`.
    var onNeedsKeyframe: (() -> Void)?
    /// A keyframe ended a wait: the picture is back (after an interruption, or a new source's first).
    /// When the layer still read interrupted at that keyframe, `checkLayer` throws it away with its
    /// flush and says so first, then `onNeedsKeyframe`: for the client the picture came back and was
    /// lost again at once, so it asks again, as for a repeat (KeyframeRecovery). On `renderQueue`.
    var onPictureBack: (() -> Void)?
    /// The layer's notifications (`observeLayer`).
    private var layerObservers: [NSObjectProtocol] = []
    /// When a keyframe last ended a wait (`CACurrentMediaTime`): a decode failure posted before then
    /// is about a frame from before the picture came back. On `renderQueue`.
    private var resumedAt: CFTimeInterval = 0

    // MARK: The pointer sprite
    //
    // The Mac's cursor is never in the video (the host captures without it), so every pointer the
    // device shows is this sprite, in the Mac's live shape (kind 14). It is one of two things
    // (docs/pointer-visibility-plan.md, "What the device draws"; `StreamClient.renderPointer` decides):
    // the Mac's own pointer, while the Mac or another device moved it last, placed where kind 26
    // says it is and moved at the rate those reports come; or this device's own, for the portrait
    // trackpad (and the Pencil, with Q2's flip), placed at touch rate rather than a network round
    // trip behind, which is where the Mac's cursor in the video would be. All of it main thread.

    private let cursorView = UIView()
    private let cursorLayer = HEVCDisplayView.makeCursorLayer()
    /// Where the sprite's tip is, a fraction of the video frame, or nil when hidden: what
    /// `StreamClient.renderPointer` last handed over.
    private var pointer: CGPoint?
    /// Main-thread copy of the frame size the layer draws. Zero hides the sprite.
    private var pointerVideoSize: CGSize = .zero
    private var scopedPane: StreamFit.Pane?
    /// Unit rectangle of the frame (`ScopedFieldFocus.frame`). Nil leaves the cover unshifted.
    private var scopedFocus: CGRect?
    private var fitTransition = StreamFit.Transition()
    private var fitTimeout: DispatchWorkItem?
    private var keyboardMotion = KeyboardFrameMonitor.Motion()
    private var pictureTarget = CGRect.zero
    private var pictureUnzoomedTarget = CGRect.zero
    private var reduceMotion = false
    private var presentationLink: CADisplayLink?
    private var animationStart: CFTimeInterval = 0
    private var animationEnd: CFTimeInterval = 0
    private var activeAnimBeganAt: CFTimeInterval = 0
    private var animationStartRect = CGRect.zero
    private var animationStartUnzoomed = CGRect.zero
    private var animationOriginDelta = CGPoint.zero
    private var animationTargetSize = CGSize.zero
    private var animationStartSizeRatio = CGSize(width: 1, height: 1)
    private var animationCurve: UIView.AnimationOptions = .curveEaseInOut
    var onPresentedGeometryChange: (() -> Void)?
    var acceptsNewPointer: Bool { pointerVideoSize != .zero && fitTransition.acceptsNewPointer }
    var fittedVideoRect: CGRect { pictureUnzoomedTarget }
    var displayedVideoRect: CGRect {
        if pictureLayer.animationKeys()?.isEmpty == false, let presented = pictureLayer.presentation() {
            return presented.convert(presented.bounds, to: layer.presentation() ?? layer)
        }
        return pictureTarget
    }

    /// Read both layers at presentation time so input follows the picture during a refit.
    func displayedVideoRect(in overlay: UIView) -> CGRect? {
        guard let window, window === overlay.window else { return nil }
        if let picture = pictureLayer.presentation(), let input = overlay.layer.presentation() {
            return picture.convert(picture.bounds, to: input)
        }
        return pictureLayer.convert(pictureLayer.bounds, to: overlay.layer)
    }

    private var zoom = StreamZoom()
    private static let cursorZ: CGFloat = 100
    private static let hudZ: CGFloat = 200

    #if DEBUG
    /// The `-SillHUD 1` readout and its subscriptions to the client. nil unless that argument is set.
    private var hud: DiagnosticsHUDView?
    private var hudSubscriptions = Set<AnyCancellable>()
    #endif

    /// Where `resizeAspect` actually draws a `videoSize` frame inside `bounds`: the same letterboxed
    /// rect the layer uses, which is what maps a touch to a fraction of the frame (StreamFit, the one
    /// source for drawing and mapping). `.zero` while the video size is unknown.
    static func videoRect(in bounds: CGRect, videoSize: CGSize) -> CGRect {
        StreamFit.videoRect(in: bounds, videoSize: videoSize)
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        // The picture takes no touch: the input view over it takes every one. Zoomed (StreamZoom) it is
        // drawn far past its pane, and a clip does not clip hit testing: sideways, where the bar comes
        // before the picture, UIKit's hit test on the bar's buttons found this view at 5× (-SillHitTest).
        isUserInteractionEnabled = false
        displayLayer.videoGravity = .resizeAspect
        zoomView.isUserInteractionEnabled = false
        zoomView.backgroundColor = .clear
        zoomView.layer.anchorPoint = .zero
        zoomView.center = .zero
        addSubview(zoomView)
        picture.isUserInteractionEnabled = false
        pictureLayer.anchorPoint = .zero
        zoomView.addSubview(picture)
        pictureLayer.addSublayer(displayLayer)
        cursorView.isUserInteractionEnabled = false
        cursorView.backgroundColor = .clear
        cursorView.bounds = .zero
        cursorView.layer.zPosition = Self.cursorZ
        cursorLayer.position = .zero
        cursorView.layer.addSublayer(cursorLayer)
        addSubview(cursorView)
        observeLayer()
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { layerObservers.forEach(NotificationCenter.default.removeObserver) }

    /// The layer says it could not decode a frame, or that it needs a flush before it decodes again
    /// (iOS says so when Sill goes to the background, or another app takes the decoder): looked at on
    /// `renderQueue` at once, since a still window sends no frame that would show it (`checkLayer`).
    private func observeLayer() {
        let center = NotificationCenter.default
        layerObservers.append(center.addObserver(forName: .AVSampleBufferDisplayLayerFailedToDecode, object: displayLayer,
                                                 queue: nil) { [weak self] note in
            let error = note.userInfo?[AVSampleBufferDisplayLayerFailedToDecodeNotificationErrorKey] as? Error
            let postedAt = CACurrentMediaTime()
            self?.renderQueue?.async { [weak self] in
                // A frame enqueued before the picture came back failed: the flush that preceded the
                // keyframe already dealt with it, and acting now would throw the new picture away.
                guard let self, postedAt >= self.resumedAt else { return }
                self.checkLayer("(its notification)", failedToDecode: error)
            }
        })
        layerObservers.append(center.addObserver(forName: .AVSampleBufferDisplayLayerRequiresFlushToResumeDecodingDidChange,
                                                 object: displayLayer, queue: nil) { [weak self] _ in
            self?.renderQueue?.async { [weak self] in self?.checkLayer("(its notification)") }
        })
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // A standalone layer renders at 1× unless told otherwise; the arrow should be crisp.
        if let scale = window?.screen.scale { cursorLayer.contentsScale = scale }
        if window == nil {
            presentationLink?.invalidate()
            presentationLink = nil
        } else if pictureLayer.animationKeys()?.isEmpty == false {
            followPresentation()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layoutPicture()
        #if DEBUG
        if let hud {
            // Rotation reparents this view into a new SwiftUI host; keep the readout above anything
            // added since and pinned to the new bounds (the part of them the zoom shows).
            bringSubviewToFront(hud)
            if let scopedPane {
                hud.place(in: scopedPane.visibleBounds, scale: 1)
            } else {
                hud.place(in: zoom.visibleRect(in: bounds.size), scale: zoom.scale)
            }
        }
        #endif
    }

    func setScopedPane(_ pane: StreamFit.Pane?, motion: KeyboardFrameMonitor.Motion, reduceMotion: Bool, zoom: StreamZoom, focus: CGRect? = nil) {
        let zoomOnly = pane != nil && pane == scopedPane && zoom != self.zoom
        let insetChanged = pane?.inset != scopedPane?.inset && pane?.size == scopedPane?.size
        // The picture already fits the sample's aspect. Fill that rect even if the compositor
        // presents the retained image for a refresh while the replacement format decodes.
        if (pane == nil) != (scopedPane == nil) {
            displayLayer.videoGravity = pane == nil ? .resizeAspect : .resize
        }
        scopedPane = pane
        scopedFocus = focus
        keyboardMotion = motion
        self.reduceMotion = reduceMotion
        if pane == nil { fitTransition = StreamFit.Transition() }
        setZoom(zoom)
        layoutPicture(zoomOnly: zoomOnly, insetChanged: insetChanged)
    }

    /// Editor reveal can run before SwiftUI hands the changed pane to the display view.
    func targetVideoRect(in pane: StreamFit.Pane) -> CGRect {
        var next = fitTransition
        next.update(pane: pane, frame: pointerVideoSize, now: CACurrentMediaTime())
        return next.rect(frame: pointerVideoSize, zoom: zoom, focus: scopedFocus)
    }

    private func zoomTransform(for pane: StreamFit.Pane?) -> CGAffineTransform {
        guard let pane else { return .identity }
        // Below 1× too, for a shared window pinched out to its aspect fit (StreamZoom.windowFitScale).
        return zoom.drawTransform(in: pane.zoomSize)
    }

    private func layoutPicture(replacingFormat: Bool = false, zoomOnly: Bool = false, insetChanged: Bool = false) {
        let now = CACurrentMediaTime()
        let oldDeadline = fitTransition.deadline
        var animate = false
        let unzoomed: CGRect
        let nextZoomTransform: CGAffineTransform
        if let scopedPane {
            animate = fitTransition.update(pane: scopedPane, frame: pointerVideoSize, now: now)
            unzoomed = fitTransition.rect(frame: pointerVideoSize, zoom: zoom, focus: scopedFocus)
            nextZoomTransform = zoomTransform(for: scopedPane)
        } else {
            unzoomed = Self.videoRect(in: bounds, videoSize: pointerVideoSize)
            nextZoomTransform = .identity
        }
        if window?.windowScene?.activationState == .foregroundActive {
            rememberPiPCrop(fitted: unzoomed)
        }
        let contentSize = unzoomed.size
        let rect = unzoomed.isEmpty ? .zero : unzoomed.applying(nextZoomTransform)
        if oldDeadline != fitTransition.deadline {
            fitTimeout?.cancel()
            fitTimeout = nil
        }
        if let deadline = fitTransition.deadline, !fitTransition.replacementPending {
            if fitTimeout == nil {
                let timer = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.fitTimeout = nil
                    self.layoutPicture()
                }
                fitTimeout = timer
                DispatchQueue.main.asyncAfter(deadline: .now() + max(0, deadline - now), execute: timer)
            }
        } else {
            fitTimeout?.cancel()
            fitTimeout = nil
        }

        guard rect != pictureTarget || unzoomed != pictureUnzoomedTarget || nextZoomTransform != zoomView.transform
                || contentSize != picture.bounds.size
                || (reduceMotion && pictureLayer.animationKeys()?.isEmpty == false) else { return }

        // Pinch/pan zoom updates `zoomView` above `picture` without cancelling or changing `picture`'s
        // running refit animation curve whenever the unzoomed layout target itself did not change.
        if zoomOnly, unzoomed == pictureUnzoomedTarget, contentSize == picture.bounds.size, !reduceMotion {
            pictureTarget = rect
            animationStartRect = animationStartUnzoomed.isEmpty ? .zero : animationStartUnzoomed.applying(nextZoomTransform)
            UIView.performWithoutAnimation {
                zoomView.bounds = bounds
                zoomView.center = .zero
                zoomView.transform = nextZoomTransform
            }
            placeCursor()
            onPresentedGeometryChange?()
            return
        }

        let previous = displayedVideoRect
        var previousUnzoomed = previous.isEmpty ? .zero : previous.applying(nextZoomTransform.inverted())
        var duration = keyboardMotion.duration
        var curve: UIView.AnimationOptions = .curveEaseInOut
        let keyboardRemaining = keyboardMotion.remaining(at: now)
        // Start with the keyboard's timing, and let a quick reply finish in its interval while
        // flooring a late replacement so it never snaps across the whole height in 1–2 refreshes.
        if !zoomOnly, (insetChanged || animate || replacingFormat), keyboardRemaining > 0 {
            duration = replacingFormat ? max(0.16, keyboardRemaining) : keyboardRemaining
            curve = keyboardMotion.options
        }

        if zoomOnly {
            if animationEnd > now, animationEnd > animationStart,
               animationTargetSize.width > 0, animationTargetSize.height > 0, !unzoomed.isEmpty {
                let u = CGFloat((now - animationStart) / (animationEnd - animationStart))
                previousUnzoomed = StreamFit.continuedAnimationRect(
                    target: unzoomed,
                    animationTargetSize: animationTargetSize,
                    originDelta: animationOriginDelta,
                    startSizeRatio: animationStartSizeRatio,
                    progress: u
                )
                duration = animationEnd - now
                curve = animationCurve
                animate = duration > 0.001
            } else {
                animate = false
            }
        }
        let startUnzoomed = StreamFit.animationStart(from: previousUnzoomed, to: unzoomed,
                                                     animate: (animate || replacingFormat) && !reduceMotion && duration > 0)
        let start = startUnzoomed.isEmpty ? .zero : startUnzoomed.applying(nextZoomTransform)
        pictureTarget = rect
        pictureUnzoomedTarget = unzoomed
        if !zoomOnly || !animate {
            animationStart = 0
            animationEnd = 0
            activeAnimBeganAt = 0
            animationStartRect = .zero
            animationStartUnzoomed = .zero
            animationOriginDelta = .zero
            animationTargetSize = .zero
            animationStartSizeRatio = CGSize(width: 1, height: 1)
        }
        let cursorStart = cursorPoint(in: startUnzoomed != unzoomed ? start : rect)
        let cursorTarget = cursorPoint(in: rect)
        UIView.performWithoutAnimation {
            pictureLayer.removeAllAnimations()
            cursorView.layer.removeAllAnimations()
            zoomView.bounds = bounds
            zoomView.center = .zero
            zoomView.transform = nextZoomTransform
            picture.transform = .identity
            // Keep the video layer at its fitted size as the picture zooms. The zero anchor
            // makes the UIView's center the picture's top-left corner.
            picture.bounds = CGRect(origin: .zero, size: contentSize)
            picture.center = unzoomed.origin
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            displayLayer.frame = picture.bounds
            #if DEBUG
            debugFrame?.frame = picture.bounds
            #endif
            let unscale = scopedPane == nil ? 1 / zoom.scale : 1
            cursorLayer.setAffineTransform(CGAffineTransform(scaleX: unscale, y: unscale))
            if let cursorStart {
                cursorView.center = cursorStart
                cursorLayer.isHidden = false
            } else {
                cursorLayer.isHidden = true
            }
            CATransaction.commit()
            if startUnzoomed != unzoomed {
                // Start with all four presented edges. A uniform scale would snap the height
                // at a format change; interpolate both axes until the new frame is at native aspect.
                picture.transform = CGAffineTransform(scaleX: startUnzoomed.width / contentSize.width,
                                                       y: startUnzoomed.height / contentSize.height)
                picture.center = startUnzoomed.origin
            }
        }
        if startUnzoomed != unzoomed {
            animationStartUnzoomed = startUnzoomed
            animationStartRect = start
            if !zoomOnly {
                animationStart = now
                animationEnd = now + duration
                animationOriginDelta = CGPoint(x: startUnzoomed.minX - unzoomed.minX,
                                               y: startUnzoomed.minY - unzoomed.minY)
                animationTargetSize = unzoomed.size
                animationStartSizeRatio = CGSize(width: startUnzoomed.width / unzoomed.width,
                                                 height: startUnzoomed.height / unzoomed.height)
                animationCurve = curve
            }
            UIView.animate(withDuration: duration, delay: 0, options: [curve, .allowUserInteraction]) {
                self.picture.transform = .identity
                self.picture.center = unzoomed.origin
                if let cursorTarget {
                    self.cursorView.center = cursorTarget
                }
            }
            // Pin both layers' CAAnimations to the exact same explicit beginTime and .both fillMode
            // so a mid-animation pointer update (`placeCursor`) mirrors pictureLayer with zero phase skew.
            let explicitBeginTime = pictureLayer.convertTime(now, from: nil)
            activeAnimBeganAt = explicitBeginTime
            for layer in [pictureLayer, cursorView.layer] {
                for key in layer.animationKeys() ?? [] {
                    if let copy = layer.animation(forKey: key)?.copy() as? CAAnimation {
                        copy.beginTime = explicitBeginTime
                        copy.fillMode = .both
                        layer.add(copy, forKey: key)
                    }
                }
            }
        }
        if scopedPane != nil { followPresentation() }
        onPresentedGeometryChange?()
    }

    private func followPresentation() {
        guard window != nil, presentationLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(presentationTick))
        link.add(to: .main, forMode: .common)
        presentationLink = link
    }

    @objc private func presentationTick() {
        if pictureLayer.animationKeys()?.isEmpty != false {
            presentationLink?.invalidate()
            presentationLink = nil
        }
        onPresentedGeometryChange?()
    }

    private func cursorPoint(in rect: CGRect) -> CGPoint? {
        guard let p = pointer, !rect.isEmpty else { return nil }
        return CGPoint(x: rect.minX + min(max(p.x, 0), 1) * rect.width,
                       y: rect.minY + min(max(p.y, 0), 1) * rect.height)
    }

    /// Unscoped streams still apply zoom in SwiftUI. Scoped streams apply it to the picture alone.
    private func setZoom(_ new: StreamZoom) {
        guard new != zoom else { return }
        zoom = new
        placeCursor()
        #if DEBUG
        if hud != nil { setNeedsLayout() }
        #endif
    }

    #if DEBUG
    /// Shows the diagnostics readout fed by `client`, when launched with `-SillHUD 1`. Idempotent:
    /// the view is shared across layouts, so every re-host calls this and only the first one counts.
    func attachDiagnostics(to client: StreamClient) {
        guard DiagnosticsHUDView.isEnabled, hud == nil else { return }
        let hud = DiagnosticsHUDView(frame: .zero)
        hud.layer.zPosition = Self.hudZ   // above the pointer sprite
        addSubview(hud)
        self.hud = hud
        // [weak hud]: the view owns the subscriptions, the subscriptions must not own the view.
        Publishers.CombineLatest(client.$linkStats, client.$videoSize)
            .receive(on: DispatchQueue.main)
            .sink { [weak hud] stats, size in hud?.update(stats: stats, videoSize: size) }
            .store(in: &hudSubscriptions)
        setNeedsLayout()
    }
    #endif

    /// Shows the sprite at `p` (a fraction of the video frame) or hides it (nil): the Mac's pointer
    /// or this device's own, whichever `StreamClient.renderPointer` says. Up to 120 times a second.
    /// Main thread.
    func setPointer(_ p: CGPoint?) {
        let changed = pointer != p
        pointer = p
        placeCursor()
        if changed { updatePiPCursor() }
    }

    #if DEBUG
    /// The layout harness (`-SillPointer`): the frame size the sprite needs, as the host's parameter
    /// sets would give it, for a mock that never streams; and a dim rectangle where that frame is
    /// drawn, so a photo shows what the sprite points into (the mock's picture is black).
    func debugFrameSize(_ size: CGSize) {
        pointerVideoSize = size
        if debugFrame == nil {
            let frame = CALayer()
            frame.backgroundColor = UIColor(Color(hex: AppShareDesign.Bg.surface)).cgColor
            frame.zPosition = Self.cursorZ - 1
            pictureLayer.addSublayer(frame)
            debugFrame = frame
        }
        layoutPicture()
    }

    /// `debugFrameSize`'s rectangle; nil unless the harness asked for it.
    private var debugFrame: CALayer?
    #endif

    /// Gives the sprite the Mac's current cursor image (I-beam, hand, resize…) with its hotspot at
    /// the layer's anchor, or falls back to the built-in arrow when nil. Sizes are Mac points, drawn
    /// 1:1 in device points. Main thread, never animated.
    func setCursorShape(_ shape: StreamClient.CursorShape?) {
        cursorShape = shape
        defer { updatePiPCursor() }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if let shape, let cg = shape.image.cgImage, shape.size.width > 0, shape.size.height > 0 {
            cursorLayer.path = nil
            cursorLayer.shadowPath = nil
            cursorLayer.shadowOpacity = 0
            cursorLayer.contents = cg
            cursorLayer.contentsGravity = .resize
            cursorLayer.bounds = CGRect(origin: .zero, size: shape.size)
            cursorLayer.anchorPoint = CGPoint(x: shape.hotspot.x / shape.size.width, y: shape.hotspot.y / shape.size.height)
        } else {
            let arrow = Self.arrowPath
            cursorLayer.contents = nil
            cursorLayer.path = arrow
            cursorLayer.shadowPath = arrow
            cursorLayer.shadowOpacity = 0.3
            cursorLayer.bounds = arrow.boundingBox
            cursorLayer.anchorPoint = .zero
        }
        placeCursor()
    }

    private func activePictureAnimation() -> CABasicAnimation? {
        guard let keys = pictureLayer.animationKeys(), !keys.isEmpty else { return nil }
        for prefix in ["position", "transform"] {
            if let key = keys.first(where: { $0 == prefix || $0.hasPrefix(prefix + "-") }),
               let anim = pictureLayer.animation(forKey: key) as? CABasicAnimation {
                return anim
            }
        }
        return nil
    }

    /// Puts the sprite's tip on the pointer inside the letterboxed video rect, or hides it when
    /// there is no pointer or no video yet. Never animated: an implicit 0.25 s action on a
    /// standalone layer is exactly the lag the sprite exists to remove. Main thread.
    private func placeCursor() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let unscale = scopedPane == nil ? 1 / zoom.scale : 1
        cursorLayer.setAffineTransform(CGAffineTransform(scaleX: unscale, y: unscale))
        guard let targetTip = cursorPoint(in: pictureTarget) else {
            cursorView.layer.removeAllAnimations()
            cursorLayer.isHidden = true
            return
        }
        cursorLayer.isHidden = false
        cursorView.layer.removeAllAnimations()
        if !reduceMotion, let pictureAnim = activePictureAnimation(),
           let startTip = cursorPoint(in: animationStartRect),
           let anim = pictureAnim.copy() as? CABasicAnimation {
            // Mirror the picture's exact running CAAnimation (same beginTime, duration, curve/spring)
            // so even a 120 Hz moving pointer stays locked to the picture's presentation curve.
            anim.keyPath = "position"
            if activeAnimBeganAt > 0 {
                anim.beginTime = activeAnimBeganAt
            }
            anim.fillMode = .both
            if anim.isAdditive {
                anim.fromValue = NSValue(cgPoint: CGPoint(x: startTip.x - targetTip.x, y: startTip.y - targetTip.y))
                anim.toValue = NSValue(cgPoint: .zero)
            } else {
                anim.fromValue = NSValue(cgPoint: startTip)
                anim.toValue = NSValue(cgPoint: targetTip)
            }
            cursorView.layer.position = targetTip
            cursorView.layer.add(anim, forKey: "position")
        } else {
            cursorView.center = targetTip
        }
    }

    /// A macOS-style arrow, about 20 pt tall: white, 1 pt black outline, a soft shadow. Its tip is
    /// the hotspot and sits at the layer's origin, so `position` is the point being pointed at.
    static let arrowPath: CGPath = {
        let arrow = CGMutablePath()
        arrow.addLines(between: [
            CGPoint(x: 0, y: 0),        // tip
            CGPoint(x: 0, y: 16.8),     // down the straight left edge
            CGPoint(x: 4.0, y: 12.8),   // in to the tail
            CGPoint(x: 6.8, y: 19.2),   // tail, lower left
            CGPoint(x: 9.6, y: 18.0),   // tail, lower right
            CGPoint(x: 6.9, y: 12.0),   // back up to the head
            CGPoint(x: 12.0, y: 12.0),  // right wing
        ])
        arrow.closeSubpath()
        return arrow
    }()

    private static func makeCursorLayer() -> CAShapeLayer {
        let arrow = arrowPath
        let shape = CAShapeLayer()
        shape.path = arrow
        shape.fillColor = UIColor.white.cgColor
        shape.strokeColor = UIColor.black.cgColor
        shape.lineWidth = 1
        shape.lineJoin = .round        // a mitred 45° tip would poke 1.3 pt past the hotspot
        shape.bounds = arrow.boundingBox
        shape.anchorPoint = .zero
        shape.shadowPath = arrow       // spares Core Animation an offscreen pass to find the shape
        shape.shadowColor = UIColor.black.cgColor
        shape.shadowOpacity = 0.3
        shape.shadowRadius = 1
        shape.shadowOffset = CGSize(width: 0, height: 1)
        shape.zPosition = cursorZ
        shape.isHidden = true
        return shape
    }

    // MARK: - Zoomed Picture in Picture

    /// Capture only the geometry that produced the accepted inline picture. Background layouts
    /// and a subsequent source cannot change the crop belonging to this PiP transition.
    private func rememberPiPCrop(fitted: CGRect) {
        guard scopedPane == nil, zoom.isZoomed, bounds.size == zoom.pane,
              let crop = PictureInPicturePolicy.pixelCrop(visible: zoom.visibleRect(in: bounds.size),
                                                          fitted: fitted, video: pointerVideoSize), !crop.isEmpty else {
            foregroundCrop = nil
            return
        }
        foregroundCrop = generationLock.withLock {
            guard reportedGeneration == latestGeneration else { return nil }
            return (latestGeneration, pipSourceRevision, crop)
        }
    }

    func beginPiPCrop(source: StreamSource, display: Int?) {
        if window?.windowScene?.activationState == .foregroundActive { rememberPiPCrop(fitted: pictureUnzoomedTarget) }
        guard pipGeneration == nil, let crop = foregroundCrop, let cursor = pipCursor else { return }
        let generation = crop.generation
        pipGeneration = generation
        activeRenderQueue.async { [weak self] in
            guard let self, self.pipSource?.matches(source: source, display: display) == true, self.pipSourceRevision == crop.sourceRevision, self.pipSourceHasKeyframe,
                  self.sampleGate.generation == generation, !self.waitingForKeyframe,
                  !self.frozen, let format = self.formatDescription,
                  let frame = PictureInPictureFrame(format: format, crop: crop.rect, cursor: cursor) else { return }
            self.pipFrame = frame
            self.onNeedsKeyframe?()
        }
    }

    func endPiPCrop() {
        guard let generation = pipGeneration else { return }
        pipGeneration = nil
        activeRenderQueue.async { [weak self] in
            guard let self, self.sampleGate.generation == generation else { return }
            self.retirePiPCrop()
        }
    }

    /// The incoming catalog is serialized with video. A same-format source switch, lock or
    /// scoped grant retires the crop before its next packet, even while main is still catching up.
    func setPiPSource(_ source: PiPPictureOwner?, locking: Bool) {
        if locking && frozen { blank() }
        guard source != pipSource else { return }
        pipSource = source
        generationLock.withLock { pipSourceRevision &+= 1 }
        pipSourceHasKeyframe = false
        retirePiPCrop()
    }

    // The next ordinary IDR supplies the full picture. A cached desktop image must
    // never be replayed by a delayed AVKit stop, including after the Mac locks.
    private func retirePiPCrop(replacingWithKeyframe: Bool = false) {
        guard pipFrame != nil else { return }
        pipFrame = nil
        displayLayer.flushAndRemoveImage()
        guard !replacingWithKeyframe else { return }
        waitingForKeyframe = true
        if !frozen { onNeedsKeyframe?() }
    }

    private static let pipArrow: CGImage? = {
        let size = CGSize(width: 14, height: 21)
        return UIGraphicsImageRenderer(size: size).image { renderer in
            let ctx = renderer.cgContext
            ctx.translateBy(x: 1, y: 1)
            ctx.addPath(HEVCDisplayView.arrowPath)
            ctx.setFillColor(UIColor.white.cgColor)
            ctx.setStrokeColor(UIColor.black.cgColor)
            ctx.setLineJoin(.round)
            ctx.drawPath(using: .fillStroke)
        }.cgImage
    }()

    private var pipCursor: PictureInPictureFrame.Cursor? {
        if let shape = cursorShape, let image = shape.image.cgImage, shape.size.width > 0, shape.size.height > 0 {
            return .init(point: pointer, image: image, size: shape.size, hotspot: shape.hotspot)
        }
        guard let image = Self.pipArrow else { return nil }
        return .init(point: pointer, image: image, size: CGSize(width: 14, height: 21), hotspot: CGPoint(x: 1, y: 1))
    }

    /// A cursor report can be the only change on a still Mac. Coalesce it on the same queue
    /// as the pictures and recheck the owner and pause state before displaying anything.
    private func updatePiPCursor() {
        guard let generation = pipGeneration, let cursor = pipCursor else { return }
        activeRenderQueue.async { [weak self] in
            guard let self, self.sampleGate.generation == generation, let frame = self.pipFrame else { return }
            frame.cursor = cursor
            self.schedulePiPRedraw(frame)
        }
    }

    /// Keep the newest decoded image and cursor. A burst of video or pointer updates costs
    /// at most one composition per tick, including the final update on a still picture.
    private func schedulePiPRedraw(_ frame: PictureInPictureFrame) {
        guard !frozen, !waitingForKeyframe, !frame.redrawPending else { return }
        frame.redrawPending = true
        let delay = max(0, frame.nextDisplayTime - CACurrentMediaTime())
        activeRenderQueue.asyncAfter(deadline: .now() + delay) { [weak self, weak frame] in
            guard let self, let frame else { return }
            frame.redrawPending = false
            guard self.pipFrame === frame, !self.frozen, !self.waitingForKeyframe, frame.lastImage != nil else { return }
            if let sample = frame.sample() {
                self.displayLayer.enqueue(sample)
            } else {
                self.retirePiPCrop()
            }
        }
    }

    private func publishGeneration(_ gen: StreamFit.SampleGate<CMSampleBuffer>.Generation) {
        if pipFrame != nil { displayLayer.flushAndRemoveImage() }
        pipFrame = nil
        generationLock.lock()
        latestGeneration = gen
        generationLock.unlock()
    }

    private func isCurrentGeneration(_ gen: StreamFit.SampleGate<CMSampleBuffer>.Generation) -> Bool {
        generationLock.lock()
        let current = latestGeneration
        generationLock.unlock()
        return current == gen
    }

    private func acceptSizeReport(for gen: StreamFit.SampleGate<CMSampleBuffer>.Generation) -> Bool {
        generationLock.lock()
        defer { generationLock.unlock() }
        guard latestGeneration == gen else { return false }
        reportedGeneration = gen
        return true
    }

    private func isCurrentGrant(_ grant: UInt64) -> Bool {
        generationLock.lock()
        let current = latestGeneration.grant
        generationLock.unlock()
        return current == grant
    }

    /// Runs exclusively on `renderQueue`, serializing all `displayLayer` enqueue/flush calls.
    func apply(_ ps: ParameterSets, preservingImage: Bool = false) {
        // The host repeats the parameter sets with every keyframe. Only a real change (a new source,
        // a resize) needs a new format description and a decoder flush. Repeats leave it playing.
        let encoded = ps.encoded()
        if encoded == lastParameterSets, formatDescription != nil { return }
        let buffers = ps.sets.map { set -> UnsafeMutablePointer<UInt8> in
            let p = UnsafeMutablePointer<UInt8>.allocate(capacity: set.count)
            set.copyBytes(to: p, count: set.count)
            return p
        }
        defer { buffers.forEach { $0.deallocate() } }
        let pointers = buffers.map { UnsafePointer($0) }
        let sizes = ps.sets.map(\.count)

        var desc: CMVideoFormatDescription?
        let status = CMVideoFormatDescriptionCreateFromHEVCParameterSets(
            allocator: nil, parameterSetCount: pointers.count, parameterSetPointers: pointers,
            parameterSetSizes: sizes, nalUnitHeaderLength: Int32(ps.nalUnitHeaderLength),
            extensions: nil, formatDescriptionOut: &desc)
        guard status == noErr, let desc else {
            formatDescription = nil
            pendingFormatSize = nil
            waitingForKeyframe = true
            replacementRecovery?.cancel()
            replacementRecovery = nil
            preservesImageAtFormatChange = false
            publishGeneration(sampleGate.beginNewFormat())
            print("format description failed: \(status)")
            return
        }
        let gen = sampleGate.beginNewFormat()
        publishGeneration(gen)
        lastParameterSets = encoded
        formatDescription = desc
        waitingForKeyframe = true
        pendingFormatSize = Self.size(of: desc)
        replacementRecovery?.cancel()
        replacementRecovery = nil
        if replacingScopedPicture {
            // Keep the departing picture during the sibling handoff only until its new IDR.
            preservesImageAtFormatChange = false
            scopedFormatChanged = true
            return
        }
        if preservingImage, let lastEnqueuedSize {
            preservesImageAtFormatChange = pendingFormatSize != lastEnqueuedSize
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isCurrentGeneration(gen) else { return }
                self.fitTransition.replacementPending = true
                self.layoutPicture()
            }
            let recovery = DispatchWorkItem { [weak self] in
                guard let self, self.waitingForKeyframe, self.sampleGate.generation == gen else { return }
                self.onNeedsKeyframe?()
            }
            replacementRecovery = recovery
            activeRenderQueue.asyncAfter(deadline: .now() + Self.replacementRecoveryDelay, execute: recovery)
        } else {
            preservesImageAtFormatChange = false
        }
        if preservesImageAtFormatChange {
            displayLayer.flush()
        } else {
            displayLayer.flushAndRemoveImage()
        }
    }

    private static func size(of format: CMVideoFormatDescription) -> CGSize {
        let dimensions = CMVideoFormatDescriptionGetDimensions(format)
        return CGSize(width: CGFloat(dimensions.width), height: CGFloat(dimensions.height))
    }

    /// Picture in Picture's pause (`on`) and play: paused, frames are dropped before they are decoded and the
    /// layer keeps its last picture; played again, the picture waits for a keyframe, since the frames in
    /// between were never decoded, and the client is told it needs one (`onNeedsKeyframe`: KeyframeRecovery
    /// asks the Mac, which a still window would otherwise never send). On `renderQueue`.
    func setFrozen(_ on: Bool) {
        guard on != frozen else { return }
        frozen = on
        #if DEBUG
        print("display: \(on ? "frozen: Picture in Picture is paused" : "frozen no more: waiting for a keyframe")")
        #endif
        if on, sampleGate.hasPendingBatch {
            let gen = sampleGate.beginNewFormat()
            discardPendingReplacementToRetained(gen: gen, formatDescription: formatDescription)
        }
        guard !on, formatDescription != nil else { return }
        waitingForKeyframe = true
        onNeedsKeyframe?()
    }

    /// An unlocked, in-session scoped replacement. Keep the current decoder and picture while
    /// waiting for the new window's parameters and first keyframe.
    func beginScopedPictureChange() {
        // An outstanding layout acknowledgement from the departing grant must not drain
        // its queued samples, even if the new scope sends the same parameter sets.
        let gen = sampleGate.beginNewGrant()
        publishGeneration(gen)
        replacementRecovery?.cancel()
        replacementRecovery = nil
        pendingFormatSize = formatDescription.map { Self.size(of: $0) }
        preservesImageAtFormatChange = false
        waitingForKeyframe = true
        replacingScopedPicture = true
        scopedFormatChanged = false
    }

    /// A locked Mac (docs/locked-mac-plan.md): the picture removed at once, nothing shown until the next
    /// keyframe, the format kept. On `renderQueue` (the client's network queue), as `apply` and `enqueue`.
    func blank() {
        let gen = discardImage(newGrant: false)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isCurrentGeneration(gen), self.fitTransition.replacementPending else { return }
            self.fitTransition.replacementPending = false
            self.layoutPicture()
        }
    }

    @discardableResult
    private func discardImage(newGrant: Bool) -> StreamFit.SampleGate<CMSampleBuffer>.Generation {
        replacingScopedPicture = false
        scopedFormatChanged = false
        preservesImageAtFormatChange = false
        lastEnqueuedSize = nil
        replacementRecovery?.cancel()
        replacementRecovery = nil
        waitingForKeyframe = true
        let gen = newGrant ? sampleGate.beginNewGrant() : sampleGate.beginNewFormat()
        pipFrame = nil
        generationLock.lock()
        if !newGrant, reportedGeneration != latestGeneration, let desc = formatDescription {
            pendingFormatSize = Self.size(of: desc)
        }
        if !newGrant, reportedGeneration == latestGeneration {
            reportedGeneration = gen  // the lock screen preserves the reported size of this format
        }
        latestGeneration = gen
        generationLock.unlock()
        displayLayer.flushAndRemoveImage()
        return gen
    }

    /// A new grant or session: drop the image and forget the format so the source starts clean.
    /// A frozen session is let go by the client on the render queue after any queued freeze.
    func clear() {
        pipSource = nil
        pipSourceHasKeyframe = false
        formatDescription = nil
        lastParameterSets = nil
        pendingFormatSize = nil
        #if DEBUG
        interruptedAt = nil
        #endif
        let gen = discardImage(newGrant: true)
        // Clear the renderer's size before another grant publishes its first usable frame.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isCurrentGrant(gen.grant) else { return }
            self.pointerVideoSize = .zero
            self.fitTransition = StreamFit.Transition()
            self.fitTimeout?.cancel()
            self.fitTimeout = nil
            self.layoutPicture()
        }
    }

    func enqueue(_ data: Data, isKeyframe: Bool) -> Bool {
        // Picture in Picture paused: nothing decoded, the last picture kept (`setFrozen`).
        guard let desc = formatDescription, !frozen, !data.isEmpty else { return false }
        let startsCrop = isKeyframe && pipFrame.map { $0.lastImage == nil } == true
        let resuming = waitingForKeyframe || startsCrop
        guard !resuming || isKeyframe else { return false }

        let count = data.count
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: count, blockAllocator: nil,
                                                 customBlockSource: nil, offsetToData: 0, dataLength: count, flags: 0,
                                                 blockBufferOut: &block) == noErr, let block,
              CMBlockBufferAssureBlockMemory(block) == noErr else { return false }
        let replaced = data.withUnsafeBytes { raw in
            CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: count)
        }
        guard replaced == noErr else { return false }

        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .invalid, decodeTimeStamp: .invalid)
        var size = count
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: desc, sampleCount: 1,
                                        sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                                        sampleSizeEntryCount: 1, sampleSizeArray: &size,
                                        sampleBufferOut: &sample) == noErr, let sample else { return false }

        // Show each frame as soon as it decodes instead of scheduling by timestamp.
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as NSArray?,
           let first = attachments.firstObject as? NSMutableDictionary {
            first[kCMSampleAttachmentKey_DisplayImmediately as String] = true
        }

        var lost: Error?
        #if DEBUG
        if resuming, interruptedAt != nil, keyframesToLose > 0 {     // -SillKeyframeLost
            keyframesToLose -= 1
            print("display: -SillKeyframeLost: the keyframe that ends the wait is thrown away, as though the layer still read failed (\(keyframesToLose) more)")
            lost = NSError(domain: "SillKeyframeLost", code: 0)
        }
        #endif
        if checkLayer("at a frame", failedToDecode: lost, droppingKeyframe: resuming) { return false }
        // A scope's input cannot become live while an outgoing image using a different
        // decoder format remains visible. This does not apply to same-grant resize samples.
        if scopedFormatChanged { displayLayer.flushAndRemoveImage() }
        if resuming { waitingForKeyframe = false }
        replacingScopedPicture = false
        scopedFormatChanged = false
        if let size = pendingFormatSize {
            let replacing = preservesImageAtFormatChange
            replacementRecovery?.cancel()
            replacementRecovery = nil
            pendingFormatSize = nil
            preservesImageAtFormatChange = false
            if replacing {
                // Hold the replacement keyframe (and any immediate deltas) on the single render queue
                // until main commits the matching layout for this exact `(grant, format)` generation.
                // Input remains gated (`replacementPending == true`) and `lastEnqueuedSize` stays at
                // the retained picture's size until `drainPendingReplacement` actually enqueues the IDR.
                switch sampleGate.deferReplacement(sample, bytes: count) {
                case .buffered(let gen):
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.isCurrentGeneration(gen) else { return }
                        self.fitTransition.replacementPending = true
                        self.pointerVideoSize = size
                        self.layoutPicture(replacingFormat: true)
                        self.activeRenderQueue.async { [weak self] in
                            self?.drainPendingReplacement(for: gen, size: size)
                        }
                    }
                case .overflow(let overflowGen):
                    handleSampleGateOverflow(overflowGen, formatDescription: desc)
                }
                return false
            } else {
                let gen = sampleGate.generation
                guard enqueueSerialized(sample, bytes: count, isKeyframe: isKeyframe, formatDescription: desc) else { return false }
                lastEnqueuedSize = size
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.acceptSizeReport(for: gen) else { return }
                    self.pointerVideoSize = size
                    self.fitTransition.replacementPending = false
                    self.layoutPicture(replacingFormat: false)
                    self.onVideoSize?(size)
                    self.onVideoSizeForPointer?(size)
                }
            }
        } else {
            guard enqueueSerialized(sample, bytes: count, isKeyframe: isKeyframe, formatDescription: desc) else { return false }
            if resuming, lastEnqueuedSize == nil {
                lastEnqueuedSize = Self.size(of: desc)
            }
        }
        if resuming { pictureDidResume() }
        return true
    }

    private func pictureDidResume() {
        resumedAt = CACurrentMediaTime()
        #if DEBUG
        if let at = interruptedAt {
            print("display: the picture is back, \(Int(((resumedAt - at) * 1000).rounded())) ms after it was interrupted")
            interruptedAt = nil
        }
        armLayerFailure()
        #endif
        onPictureBack?()
    }

    /// Runs exclusively on `activeRenderQueue`, strictly serialized with all flushes and enqueues.
    /// Publishes the replacement size and opens input ONLY after the IDR actually enters `displayLayer`.
    private func drainPendingReplacement(for acknowledged: StreamFit.SampleGate<CMSampleBuffer>.Generation, size: CGSize) {
        guard let samples = sampleGate.drain(for: acknowledged) else { return }
        lastEnqueuedSize = size
        for sample in samples {
            displayLayer.enqueue(sample)
        }
        pictureDidResume()
        DispatchQueue.main.async { [weak self] in
            guard let self, self.acceptSizeReport(for: acknowledged) else { return }
            self.fitTransition.replacementPending = false
            self.layoutPicture()
            self.onVideoSize?(size)
            self.onVideoSizeForPointer?(size)
        }
    }

    /// Runs exclusively on `activeRenderQueue`: when a pending replacement batch is discarded before
    /// drain (overflow, freeze, or layer interruption), re-arms pending format tracking and restores
    /// main-thread input gating against the still-retained picture until a recovery keyframe lands.
    private func discardPendingReplacementToRetained(gen: StreamFit.SampleGate<CMSampleBuffer>.Generation,
                                                     formatDescription desc: CMVideoFormatDescription?) {
        let retainedSize = lastEnqueuedSize
        publishGeneration(gen)
        if let desc {
            pendingFormatSize = Self.size(of: desc)
            preservesImageAtFormatChange = retainedSize != nil
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isCurrentGeneration(gen) else { return }
            if let retainedSize {
                self.pointerVideoSize = retainedSize
            }
            self.fitTransition.replacementPending = true
            self.layoutPicture()
        }
    }

    /// Runs exclusively on `activeRenderQueue`: recovers from a SampleGate overflow (oversized IDR
    /// or stalled main drain) without leaving input enabled against the retained pre-replacement image.
    private func handleSampleGateOverflow(_ overflowGen: StreamFit.SampleGate<CMSampleBuffer>.Generation,
                                          formatDescription desc: CMVideoFormatDescription) {
        discardPendingReplacementToRetained(gen: overflowGen, formatDescription: desc)
        waitingForKeyframe = true
        displayLayer.flush()
        onNeedsKeyframe?()
    }

    /// Runs exclusively on `activeRenderQueue`: preserves FIFO order behind any pending replacement
    /// batch and bounds retained samples with keyframe recovery if main stalls.
    private func enqueueSerialized(_ sample: CMSampleBuffer, bytes: Int, isKeyframe: Bool, formatDescription desc: CMVideoFormatDescription) -> Bool {
        switch sampleGate.accept(sample, bytes: bytes) {
        case .enqueueNow:
            if let frame = pipFrame {
                // The playback layer still owns the compressed sequence until the crop gets
                // its first keyframe. Older hosts can continue sending deltas in the meantime.
                if !isKeyframe, frame.lastImage == nil {
                    displayLayer.enqueue(sample)
                    return true
                }
                if frame.decode(sample) {
                    if !isKeyframe, frame.redrawPending || CACurrentMediaTime() < frame.nextDisplayTime {
                        schedulePiPRedraw(frame)
                        return false
                    }
                    if let cropped = frame.sample() {
                        displayLayer.enqueue(cropped)
                        return true
                    }
                }
                // A decoder or output failure falls back to ordinary HEVC at a decodable boundary.
                retirePiPCrop(replacingWithKeyframe: isKeyframe)
                if !isKeyframe { return false }
            }
            displayLayer.enqueue(sample)
            if isKeyframe { pipSourceHasKeyframe = true }
            return true
        case .buffered:
            return false
        case .overflow:
            handleSampleGateOverflow(sampleGate.generation, formatDescription: desc)
            return false
        }
    }

    /// Whether the picture was interrupted: the layer failed (its `status`, with its `error`), could
    /// not decode a frame (`failedToDecode`, from its notification), or needs a flush before it
    /// decodes again (Sill was in the background, or another app took the decoder). If so the layer
    /// is flushed (it keeps the last image it showed), waits for a keyframe, and `onNeedsKeyframe` is
    /// told, since a still window on the Mac sends none. The Mac sends its parameter sets before
    /// every keyframe and every sample carries the format, so nothing else needs sending again. From
    /// each frame let through, the layer's notifications, and the picture's window becoming active
    /// (StreamClient). `droppingKeyframe`: the frame is the keyframe that ends the wait, which the
    /// flush throws away: `onPictureBack` is told first, so the client counts the picture back and
    /// lost again and asks again at a repeat's spacing (KeyframeRecovery), rather than taking the
    /// layer's word as part of an interruption whose keyframe already came. On `renderQueue`. True
    /// when it flushed.
    @discardableResult
    func checkLayer(_ why: String, failedToDecode: Error? = nil, droppingKeyframe: Bool = false) -> Bool {
        guard let desc = formatDescription else { return false }    // no picture yet: nothing to lose
        let failed = displayLayer.status == .failed || displayLayer.error != nil
        let needsFlush = displayLayer.requiresFlushToResumeDecoding
        guard failed || needsFlush || failedToDecode != nil else { return false }
        #if DEBUG
        let what = failedToDecode.map { "could not decode a frame (\(($0 as NSError).code))" }
            ?? (failed ? "failed (\(displayLayer.error.map { "\(($0 as NSError).domain) \(($0 as NSError).code)" } ?? "no error"))"
                       : "needs a flush to decode again")
        print("display: the picture was interrupted \(why): the layer \(what)\(needsFlush && failed ? " and needs a flush" : ""); flushed"
              + (droppingKeyframe ? " with the keyframe it waited for" : "") + ", waiting for a keyframe")
        if interruptedAt == nil { interruptedAt = CACurrentMediaTime() }
        #endif
        if sampleGate.hasPendingBatch || preservesImageAtFormatChange {
            let gen = sampleGate.beginNewFormat()
            discardPendingReplacementToRetained(gen: gen, formatDescription: desc)
        } else {
            // Keep a completed size report through same-format recovery. If the flush wins
            // against main, the next keyframe must publish the size again for the live generation.
            generationLock.lock()
            if reportedGeneration != latestGeneration {
                latestGeneration = sampleGate.beginNewFormat()
                pendingFormatSize = Self.size(of: desc)
            }
            generationLock.unlock()
        }
        displayLayer.flush()
        waitingForKeyframe = true
        if droppingKeyframe { onPictureBack?() }    // first: both reach the client in this order
        onNeedsKeyframe?()
        return true
    }

    #if DEBUG
    /// When the picture was first interrupted, for the console's "back, N ms after" line.
    private var interruptedAt: CFTimeInterval?
    /// `-SillKeyframeLost <n>` (ContentView's harness contract): the first n keyframes that end a wait
    /// after an interruption are thrown away by `checkLayer`'s flush, as though the layer still read
    /// failed when they came (as it can while another app holds the decoder), so the client's next
    /// ask runs for real.
    private var keyframesToLose = UserDefaults.standard.integer(forKey: "SillKeyframeLost")
    /// `-SillLayerFail <s>[,<s>…]` (ContentView's harness contract): at each of these seconds after the
    /// launch's first picture, a frame that cannot decode goes onto the layer, so the recovery runs for
    /// real: the layer's notification, the flush, the client's one ask (kind 44) and the Mac's keyframe.
    private static let layerFailTimes: [Double] = (UserDefaults.standard.string(forKey: "SillLayerFail") ?? "")
        .split(whereSeparator: { $0 == "," || $0 == " " }).compactMap { Double($0) }.filter { $0 > 0 }
    private var layerFailArmed = true

    /// On the first picture of the launch (`enqueue`, on `renderQueue`).
    private func armLayerFailure() {
        guard layerFailArmed, !Self.layerFailTimes.isEmpty, let queue = renderQueue else { return }
        layerFailArmed = false
        print("display: -SillLayerFail: a frame that cannot decode goes onto the layer at \(Self.layerFailTimes) s")
        for time in Self.layerFailTimes {
            queue.asyncAfter(deadline: .now() + time) { [weak self] in self?.breakLayer() }
        }
    }

    /// A sample of noise behind an HEVC NAL length far longer than the sample, marked a keyframe to be
    /// shown at once, in the stream's own format: the decoder refuses it.
    private func breakLayer() {
        guard let desc = formatDescription else { print("display: -SillLayerFail: no picture to break"); return }
        var bytes: [UInt8] = [0x7F, 0xFF, 0xFF, 0xFF, 0x26, 0x01]
        bytes += (0..<506).map { _ in UInt8.random(in: 0...255) }
        var block: CMBlockBuffer?
        var sample: CMSampleBuffer?
        var size = bytes.count
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .invalid, decodeTimeStamp: .invalid)
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes.count, blockAllocator: nil,
                                                 customBlockSource: nil, offsetToData: 0, dataLength: bytes.count, flags: 0,
                                                 blockBufferOut: &block) == noErr, let block,
              CMBlockBufferReplaceDataBytes(with: bytes, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes.count) == noErr,
              CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: desc, sampleCount: 1,
                                        sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1,
                                        sampleSizeArray: &size, sampleBufferOut: &sample) == noErr, let sample else {
            print("display: -SillLayerFail: could not make the frame"); return
        }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as NSArray?,
           let first = attachments.firstObject as? NSMutableDictionary {
            first[kCMSampleAttachmentKey_DisplayImmediately as String] = true
        }
        print("display: -SillLayerFail: a frame that cannot decode goes onto the layer now")
        displayLayer.enqueue(sample)
    }
    #endif
}

struct StreamView: UIViewRepresentable {
    let client: StreamClient
    /// The picture's zoom, which the sprite counters (`HEVCDisplayView.setZoom`).
    var zoom = StreamZoom()
    var scopedPane: StreamFit.Pane? = nil
    /// Unit rectangle of the focused field. The display view shifts the cover by it.
    var focus: CGRect? = nil
    var keyboardMotion = KeyboardFrameMonitor.Motion()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Hosts the client's single display view. SwiftUI may build the new layout's host before it
    /// dismantles the old one, so detach the view from wherever it was first.
    func makeUIView(context: Context) -> HEVCDisplayView {
        let view = client.displayView
        view.removeFromSuperview()
        #if DEBUG
        view.attachDiagnostics(to: client)
        #endif
        wirePointer(view)
        updateUIView(view, context: context)
        return view
    }

    /// Connects the client's pointer to the sprite, with no SwiftUI in between (a re-render per move
    /// is the lag this avoids). Runs on every re-host, rotation included: the hooks are plain
    /// assignments, so the newest replaces the last instead of stacking. This is the only place that
    /// sets `onPointerChange`. Main thread, like everything the closures touch.
    private func wirePointer(_ view: HEVCDisplayView) {
        let client = self.client
        client.onCursorShapeChange = { [weak view] shape in view?.setCursorShape(shape) }
        view.setCursorShape(client.cursorShape)
        client.onPointerChange = { [weak view] p in view?.setPointer(p) }
        // A new frame size (another source, an Aa resize) changes what a fraction means: this
        // device's own pointer, while it shows, starts again in the middle and the Mac's goes there
        // too (after the tour, while one shows: `pointerFrameChanged`); the Mac's arrow follows the
        // host's next report.
        view.onVideoSizeForPointer = { [weak client] _ in client?.pointerFrameChanged() }
        // Catch up with what the sprite shows now (a pointer set before this view was hosted).
        client.renderPointer()
    }

    func updateUIView(_ uiView: HEVCDisplayView, context: Context) {
        uiView.setScopedPane(scopedPane, motion: keyboardMotion, reduceMotion: reduceMotion, zoom: zoom, focus: focus)
    }
}

// MARK: - The picture's zoom

/// The picture's zoom for one stream screen (StreamZoom; issue #65): StreamScreen's, so a turn keeps it
/// and the next session starts at 1×. The input view reads it for every touch and writes it while two
/// fingers pinch or move the picture (InputOverlay's `readZoom` and `writeZoom`); only
/// `ZoomedStreamView` watches it, so a pinch redraws the picture's transform and nothing else of the
/// stream screen.
final class StreamZoomModel: ObservableObject {
    @Published private(set) var zoom = StreamZoom()

    func set(_ new: StreamZoom) {
        if new != zoom { zoom = new }
    }

    /// Another source, whoever picked it: the whole picture.
    func reset() {
        var z = zoom
        z.reset()
        set(z)
    }

    /// The picture's pane is another size: the zoom stays on the same point of the picture.
    func paneResized(to size: CGSize) {
        var z = zoom
        z.resized(to: size)
        set(z)
    }

    /// The stream's shape: the pan is kept inside the picture, and Fill covers with it.
    func pictureChanged(to size: CGSize) {
        var z = zoom
        z.setPicture(size)
        set(z)
    }

    /// A shared window's frame size (zero: none): its floor is its aspect fit.
    func windowChanged(to size: CGSize) {
        var z = zoom
        z.setWindow(size)
        set(z)
    }

    /// The focused field's shift of a shared window at rest (StreamFit.focusRest).
    func restChanged(to shift: CGSize) {
        var z = zoom
        z.setRest(shift)
        set(z)
    }

    /// Fit: all of a shared window, aspect-fitted and centred.
    func fitWindow() {
        var z = zoom
        z.fitWindow()
        set(z)
    }

    /// Full Screen Mirror's Fill or Fit: the picture starts whole in it.
    func setFraming(_ framing: StreamZoom.Framing) {
        guard framing != zoom.framing else { return }
        var z = zoom
        z.setFraming(framing)
        set(z)
    }
}

/// The stream's view as the picture's zoom shows it: scaled about the pane's middle and moved
/// (`.scaleEffect(scale).offset(offset)`, which `StreamZoom`'s mapping is the inverse of), inside the
/// pane's clip; the pointer sprite at its own size (`StreamView.zoom`).
struct ZoomedStreamView: View {
    let client: StreamClient
    @ObservedObject var zoom: StreamZoomModel
    var scopedPane: StreamFit.Pane? = nil
    /// Unit rectangle of the focused field, forwarded to the display view with the pane.
    var focus: CGRect? = nil
    var keyboardMotion = KeyboardFrameMonitor.Motion()
    /// The stream's size, for Full Screen Mirror's Fill and its pan clamp. Nil keeps the pane as the picture.
    var picture: CGSize? = nil
    /// A shared window's frame size, for its floor at aspect fit (StreamZoom.setWindow). Nil leaves it as is.
    var window: CGSize? = nil

    /// The focused field's shift of a shared window at rest, as Transition.rect draws it (StreamZoom.rest).
    private var rest: CGSize {
        guard let scopedPane, let window else { return .zero }
        return StreamFit.focusRest(pane: scopedPane, frame: window, focus: focus)
    }

    private var displayedZoom: StreamZoom {
        guard let scopedPane else { return zoom.zoom }
        var current = zoom.zoom
        current.resized(to: scopedPane.zoomSize)
        return current
    }

    var body: some View {
        let current = displayedZoom
        StreamView(client: client, zoom: current, scopedPane: scopedPane, focus: focus, keyboardMotion: keyboardMotion)
            .onGeometryChange(for: CGSize.self, of: { $0.size }) { size in
                zoom.paneResized(to: scopedPane?.zoomSize ?? size)
            }
            .onChange(of: scopedPane) { _, pane in
                if let pane { zoom.paneResized(to: pane.zoomSize) }
            }
            .onChange(of: picture, initial: true) { _, size in
                if let size { zoom.pictureChanged(to: size) }
            }
            .onChange(of: window, initial: true) { _, size in
                if let size { zoom.windowChanged(to: size) }
            }
            .onChange(of: rest, initial: true) { _, shift in zoom.restChanged(to: shift) }
            .scaleEffect(scopedPane == nil ? current.scale : 1)
            .offset(scopedPane == nil ? current.offset : .zero)
            // Drawn past the pane when zoomed, and a clip does not clip hit testing: never a touch's target
            // (sideways the bar comes before the picture, and its buttons' touches must stay theirs).
            .allowsHitTesting(false)
    }
}
