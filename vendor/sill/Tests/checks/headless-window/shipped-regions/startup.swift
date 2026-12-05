{
        let grantLock = lockGate.snapshot
        func wanted() -> Bool {
            stillWanted() && !Task.isCancelled && !shuttingDown
                && (viewerModeOwner == nil || viewerModeOwner == recipient.id)
                && (viewerModes[recipient.id] == nil || viewerModes[recipient.id]?.selected?.mode == .windows)
                && grantLock.reading == .unlocked && lockGate.snapshot == grantLock && scopedRecipientIsCurrent(recipient)
        }
        func mayLook() -> Bool {
            guard wanted() else { return false }
            if let previous {
                return scopedShare === previous && !previous.backgroundPaused && (closingPrevious || !previous.refitting)
                    && (closingPrevious || publication.grant == previous.publication)
            }
            if let restoring {
                return choice.id == restoring.windowID && scopedShare == nil && scopedStarting == restoring.reservation
            }
            if let hold, lastScopedGeneration != hold.generation { return false }
            return !sharingOneWindow
        }
        let preflight = ScopedGrantPreflight(replacing: previous != nil)
        func notePreflight(_ note: String?) {
            preflight.report(note) { scopedWindowNote = $0 }
        }
        notePreflight(nil)
        let requiredTitle = ExactWindowGrant.requiredTitle(choice.info.title, windowID: choice.id,
                                                           restoring: restoring?.windowID)
        func notePicker(_ reason: ExactWindowGrant.Reason) {
            let note: String?
            switch reason {
            case .lock:
                guard lockReading != .unlocked else { return }
                note = keepConnectionOnAbort ? CaptureReadiness.unavailable(.locked).deviceNote
                    : CaptureReadiness.unavailable(.locked).detail
            case .route:
                note = "The device connection changed. Reconnect to choose a window."
            case .access:
                reportFailure(captureGate.verdict == .denied ? .captureDenied : .unavailable)
                note = keepConnectionOnAbort ? captureReadiness.deviceNote : captureReadiness.detail
            case .vanished:
                reportFailure(.grantVanished)
                note = ExactWindowGrant.staleNote
            case .retitled:
                reportFailure(.staleWindow)
                note = "The window’s title changed. Refresh the list to choose it again."
            case .bounds:
                reportFailure(.grantProofBounds)
                note = "The Mac couldn’t confirm the window’s position. Refresh the list to try again."
            }
            notePreflight(note)
            print("Choose App: picker \(reason.rawValue)")
        }
        func noteExactStop() {
            if lockReading != .unlocked { notePicker(.lock) }
            else if !scopedRecipientIsCurrent(recipient) { notePicker(.route) }
        }
        guard scopedWindowMode, mayLook(), #available(macOS 14.2, *) else { noteExactStop(); return false }
        // ScreenCaptureKit decides, not a false preflight alone (CaptureAccessGate).
        guard await requalifyCapture() else {
            if mayLook() {
                notePicker(.access)
                let end: DarkenPolicy.AttemptEnd = captureGate.verdict == .denied ? .captureDenied : .permissions
                noteDarkenAttemptEnded(end, shareExists: scopedShare != nil, replacing: previous != nil)
            } else { noteExactStop() }
            return false
        }
        func noteLookup(_ failure: AgentAppReveal.Failure?) {
            if let failure { reportFailure(failure.stage) }
            notePreflight(failure?.note)
        }
        let initial: (content: SCShareableContent?, failure: AgentAppReveal.Failure?)
        if retryPickerCatalog {
            let look: AgentAppReveal.Look<SCShareableContent, Never> = await AgentAppReveal.poll(
                until: pickerNow + CaptureAccessGate.probeTimeout, probeTimeout: CaptureAccessGate.probeTimeout,
                now: { pickerNow }, current: mayLook, pause: { try? await Task.sleep(for: .seconds($0)) }
            ) { timeout in
                let (content, failure) = await lookupPickerContent(timeout: timeout, wanted: mayLook)
                return .init(choice: content, failure: failure, retryLookup: content == nil && captureAllowed())
            }
            initial = (look.choice, look.failure)
        } else {
            initial = await lookupPickerContent(timeout: CaptureAccessGate.probeTimeout, wanted: mayLook)
        }
        guard mayLook() else { noteExactStop(); return false }
        guard var content = initial.content else {
            noteLookup(initial.failure)
            if mayLook() {
                noteDarkenAttemptEnded(.initialCapture, shareExists: scopedShare != nil, replacing: previous != nil)
            }
            return false
        }
        // The disclosed window only. A lock, a lost route, or a capture refusal is not "that window is gone",
        // and a transient miss retries this same id. Another window of the same app is never substituted.
        // The budget is monotonic (pickerNow). A re-read cannot run past the time still left in it.
        let settleUntil = pickerNow + ExactWindowGrant.settleBudget
        var attempts = 0
        var foundWindow: SCWindow?
        var foundShare: ScopedWindowShare?
        /// True when `content` is a newer snapshot. False when a note is already set. Nil when no monotonic
        /// time remains, so the caller classifies this snapshot as the last one.
        func again() async -> Bool? {
            guard mayLook() else { noteExactStop(); return false }
            let remaining = settleUntil - pickerNow
            guard remaining > 0 else { return nil }
            let pause = min(ExactWindowGrant.retryPause, remaining)
            if pause > 0 { try? await Task.sleep(for: .milliseconds(Int((pause * 1000).rounded()))) }
            guard mayLook() else { noteExactStop(); return false }
            let budget = settleUntil - pickerNow
            guard budget > 0 else { return nil }
            let (next, failure) = await lookupPickerContent(timeout: min(CaptureAccessGate.probeTimeout, budget),
                                                            wanted: mayLook)
            guard mayLook() else { noteExactStop(); return false }
            guard let next else {
                noteLookup(failure)
                noteDarkenAttemptEnded(.initialCapture, shareExists: scopedShare != nil, replacing: false)
                return false
            }
            content = next
            return true
        }
        while foundShare == nil {
            attempts += 1
            guard mayLook() else { noteExactStop(); return false }
            let facts = Self.exactWindowFacts(choice: choice, requiredTitle: requiredTitle, windows: content.windows,
                                              locked: lockReading != .unlocked,
                                              routeCurrent: scopedRecipientIsCurrent(recipient),
                                              captureAllowed: captureAllowed())
            let last = attempts >= ExactWindowGrant.maxLooks || pickerNow >= settleUntil
            switch ExactWindowGrant.decide(facts, lastAttempt: last) {
            case .grant:
                // Decide only nominates this id. Publication waits until the last live-bounds read still
                // proves that owner, window, any required title, and the capture frame. A nil or different rect is
                // retried or refused here and is not handed to Accessibility or capture.
                switch Self.proveExactWindow(choice, requiredTitle: requiredTitle, in: content.windows, recipient: recipient,
                                             clipboard: shareClipboard,
                                             microphone: shareMicrophone && scopedMicrophoneAvailable,
                                             control: pointer || terminal, appAudio: shareAppAudio,
                                             audioDisplay: WindowCatalog.mainDisplay(in: content.displays),
                                             refreshPickedInfo: refreshPickedInfo) {
                case .proved(let found, let made):
                    foundWindow = found
                    foundShare = made
                case .reject(let reason):
                    if last { notePicker(reason); return false }
                    switch await again() {
                    case true: continue
                    case false: return false
                    case nil: notePicker(reason); return false
                    }
                }
            case .retrySame:
                switch await again() {
                case true: continue
                case false: return false
                case nil:
                    if case .refuse(let reason) = ExactWindowGrant.decide(facts, lastAttempt: true) {
                        notePicker(reason)
                        if case .access = reason {
                            noteDarkenAttemptEnded(.permissions, shareExists: scopedShare != nil, replacing: false)
                        }
                    }
                    return false
                }
            case .refuse(let reason):
                notePicker(reason)
                if case .access = reason {
                    noteDarkenAttemptEnded(.permissions, shareExists: scopedShare != nil, replacing: false)
                }
                return false
            }
        }
        let windowFound = foundWindow
        let shareFound = foundShare
        let replacementOK = validateReplacement()
        let stillLooking = mayLook()
        guard let window = windowFound, let share = shareFound, replacementOK, stillLooking else {
            if stillLooking {
                noteDarkenAttemptEnded(.initialCapture, shareExists: scopedShare != nil, replacing: previous != nil)
            }
            return false
        }
        share.pointerRequested = pointer
        if let previous, previous.connection === share.connection, previous.launched == share.launched,
           previous.process.processIdentifier == share.process.processIdentifier {
            share.siblingPreviewsEnabled = previous.siblingPreviewsEnabled
        }
        let catalog = scopedSiblings(in: content, share: share)
        share.siblings = catalog.filter { $0.id != choice.id }.sorted { $0.id < $1.id }
        let startup = share.publication.generation
        func bind() {
            if pointer, let hold, let fit = hold.fit,
               fits.entries[choice.id] == nil, choice.id == hold.windowID, share.launched == hold.launched,
               share.process.processIdentifier == hold.owner.processIdentifier, share.liveBounds() == share.frame,
               (fit.owns(share.frame) || (fit.pendingUntil.map { ContinuousClock.now < $0 } == true
                    && WindowRestore.same(share.frame, fit.placement.originalFrame))),
               let exact = sizer.scopedElement(for: window), CFEqual(exact, fit.placement.element),
               !WindowSizer.isFullScreen(exact), share.liveBounds() == share.frame {
                fits.fitted(choice.id, handle: fit.placement, before: fit.placement.originalFrame,
                            after: fit.record.set, asked: fit.record.asked)
                share.pendingFitUntil = fit.pendingUntil
            }
            lastScopedGeneration = startup
            scopedShare = share
            noteDarkenShareBegan()
            publication.prepare(share.publication)
            scopedStarting = startup
            switching = true
        }
        if previous == nil { bind() }
        defer {
            if scopedStarting == startup {
                // Hold the capture slot until the sibling task has either restored the last window
                // under a fresh generation or finished cleaning up the failed start.
                if previous == nil || scopedShare != nil {
                    scopedStarting = nil
                    switching = false
                    if scopedShare == nil { finishScopedCapture() }
                }
            }
        }
        func abort(_ stage: AgentAppReveal.Stage? = nil) -> Bool {
            if let stage {
                reportFailure(stage)
            } else if captureGate.verdict == .denied {
                reportFailure(.captureDenied)
            }
            if scopedShare === share {
                let cause = DarkenPolicy.startupStopReason(
                    locked: lockReading != .unlocked, recipientCurrent: scopedRecipientIsCurrent(recipient),
                    stage: stage?.rawValue, captureDenied: captureGate.verdict == .denied,
                    sameTicketRetry: sameTicketRetry)
                stopScopedShare(reason: cause,
                                windowSwitch: false, keepConnection: keepConnectionOnAbort && lockReading == .unlocked
                                    && scopedRecipientIsCurrent(recipient),
                                preserveOnScreenLock: lockReading == .screenLocked)
            }
            return false
        }
        func fitCurrent() -> Bool {
            if let previous, scopedShare === previous { return mayLook() && captureAllowed() }
            return wanted() && scopedShare === share && !share.backgroundPaused && captureAllowed()
                && publication.contains(startup)
        }
        func controlFailure() -> AgentAppReveal.Stage? {
            guard fitCurrent() else {
                return captureGate.verdict == .denied ? .captureDenied : .unavailable
            }
            guard let bounds = share.liveBounds() else { return .grantVanished }
            return bounds == share.frame ? nil : .grantBounds
        }
        func controlCurrent() -> Bool { controlFailure() == nil }
        let terminalUnavailableNote = "iTerm2 keyboard unavailable. Reopen the share and check iTerm2’s Python API and AppShare’s Automation permission if it still won’t open."
        if terminal {
            share.terminalRequested = true
            let connection = share.connection
            let previousGeneration = previous?.publication.generation
            let hadTerminalInput = previous?.terminal != nil
            let resolution = await ITermSessionInput.resolve(
                windowID: window.windowID, process: share.process, askPermission: requestAutomationPermission,
                canResolve: { [publication, lockGate] in
                    guard lockGate.snapshot == grantLock, connection.state == .ready else { return false }
                    if let previousGeneration { return closingPrevious || publication.contains(previousGeneration) }
                    return publication.contains(startup)
                },
                canDispatch: { [publication, lockGate] in
                    publication.contains(startup) && lockGate.established && lockGate.reading == .unlocked
                        && connection.state == .ready
                })
            if resolution.blocksGrant(askPermission: requestAutomationPermission,
                                      hadTerminalInput: hadTerminalInput) {
                terminalPreflightRefused()
                if fitCurrent() {
                    notePreflight("Terminal input is unavailable. Check iTerm2’s API and Automation permissions, or turn off terminal input to share the window.")
                }
                if scopedShare === share {
                    // The manual terminal grant can be retried on the current connection.
                    let cause = DarkenPolicy.preflightStopReason(
                        locked: lockReading != .unlocked, recipientCurrent: scopedRecipientIsCurrent(recipient))
                    sessionLog.notice("share.stop reason=\(cause, privacy: .public) win=\(share.window.windowID, privacy: .public) cutConnection=false")
                    publication.revoke(startup)
                    scopedShare = nil
                    noteDarkenShareEnded(reason: cause, windowSwitch: false)
                }
                return false
            }
            share.terminalBinding = resolution
            share.terminal?.onFailure = { [weak self, weak share] in
                guard let self, let share, self.scopedShare === share else { return }
                share.terminalBinding = .unavailable
                self.scopedWindowNote = "Terminal input paused. Stop sharing and approve the iTerm2 window again."
                self.sendScopedCatalog()
            }
        }
        var controlNote: String?
        // The recipient's own viewport asking for the fit (never another peer's), and only with control granted (View
        // Only never resizes): the window is sized through its exact Accessibility match before the picture starts,
        // and the share binds to the bounds read back.
        let wantsFit = pointer && (scopedViewports[recipient.id].map {
            $0.connection === recipient.connection && $0.viewport.fitSharedWindow == true
        } ?? false)
        var match: AXUIElement?
        if pointer {
            if let failure = controlFailure() { return abort(failure) }
            ScopedAXActions.enableManualAccessibility(for: share.process, allowsAction: controlCurrent)
            var previous: AXUIElement?
            var titleRetryUntil: ContinuousClock.Instant?
            while true {
                if let failure = controlFailure() { return abort(failure) }
                if let titleRetryUntil, ContinuousClock.now >= titleRetryUntil { break }
                var missingCGTitle = false
                let sample = sizer.scopedElement(for: window, onMissingCGTitle: { missingCGTitle = true })
                if let failure = controlFailure() { return abort(failure) }
                if let titleRetryUntil, ContinuousClock.now >= titleRetryUntil { break }
                if let previous, let sample {
                    if CFEqual(previous, sample) { match = sample }
                    break
                }
                guard sample != nil || missingCGTitle else { break }
                // A missing title on a same-frame CG entry can settle without a new pick.
                if missingCGTitle, titleRetryUntil == nil { titleRetryUntil = ContinuousClock.now + .milliseconds(1200) }
                previous = sample
                let nextSample = ContinuousClock.now + .milliseconds(80)
                if let titleRetryUntil, nextSample >= titleRetryUntil { break }
                try? await Task.sleep(until: nextSample, clock: .continuous)
            }
            let pid = share.process.processIdentifier
            if focusPickedWindow, let element = match, !WindowSizer.isFocused(element, pid: pid) {
                WindowSizer.focusPickedWindow(element, app: share.process, allowsAction: controlCurrent)
                try? await Task.sleep(for: .milliseconds(150))
                if let failure = controlFailure() { return abort(failure) }
                if let live = sizer.scopedElement(for: window), CFEqual(live, element) {
                    match = live
                    if !WindowSizer.isFocused(live, pid: pid) {
                        controlNote = "Bring the shared window to the front on the Mac to use the keyboard."
                    }
                } else {
                    match = nil
                }
            }
        }
        // Recheck the trigger and the exact frame after the last preparation await. The
        // previous picture, input and publication stay live until this point.
        guard validateReplacement() else { return abort() }
        let preparationFailure = controlFailure()
        let prepared = preflight.commit(if: preparationFailure == nil) {
            stoppedITermRestore?.task.cancel()
            stoppedITermRestore = nil
            if let previous {
                share.follow = previous.follow
                share.follow.switched(from: previous.window.windowID, closing: closingPrevious)
                stopScopedShare(reason: "sibling.replacement", windowSwitch: false, keepConnection: true, replacingWith: choice.id)
                scopedWindowNote = nil
                bind()
            }
        }
        guard prepared else { return abort(preparationFailure) }
        if let restoring {
            share.follow = restoring.follow
        }
        if let order = scopedWindowOrder(for: share) {
            _ = share.follow.observe(order: order, listed: Set(catalog.map(\.id)), active: choice.id)
        }
        if shareAppAudio { audio.prepare() }
        share.fitElement = pointer ? match : nil   // refits later need control granted, as the first fit
        if wantsFit, let match {
            if let failure = controlFailure() { return abort(failure) }
            share.refitting = true
            let bounds = await fitScopedWindow(share, element: match, allowed: fitCurrent)
            share.refitting = false
            guard let bounds else { return abort() }
            share.frame = bounds
            if let failure = controlFailure() { return abort(failure) }
        }
        if pointer {
            let pid = share.process.processIdentifier
            if let match {
                let actions = ScopedAXActions(window: match, pid: pid, windowID: share.window.windowID,
                                              launched: share.launched, frame: share.frame)
                actions.postPointerEvents = !synthetic
                actions.pointerWatch = self.pointer
                share.actions?.releaseWheel(why: "replaced")
                share.actions = actions
                actions.fieldEditor?.onSelectionChange = { [weak self, weak share] in
                    guard let self, let share, self.scopedShare === share,
                          share.terminal?.setFieldInputActive(share.routesInputToField) == true else { return }
                    self.sendScopedCatalog()
                }
                actions.fieldEditor?.onChange = { [weak self, weak share] in
                    guard let self, let share, self.scopedShare === share else { return }
                    self.sendScopedCatalog()
                }
                actions.inlineEditor?.onChange = { [weak self, weak share] in
                    guard let self, let share, self.scopedShare === share else { return }
                    share.terminal?.setFieldInputActive(share.routesInputToField)
                    if share.actions?.inlineEditor?.awaitingReply == true { share.actions?.inlineEditor?.publishDeferred = true }
                    self.sendScopedCatalog()
                }
                share.taskUI = ScopedTaskUI(window: match, process: share.process)
                // Claude's sidebar divider, dragged live (kind 205): offered for the exact Claude app only.
                if share.process.bundleIdentifier == ScopedDividerDriver.claudeBundleID {
                    share.divider = ScopedDividerDriver(window: match, pid: pid, windowID: share.window.windowID,
                                                        frame: share.frame, beforePointer: { [weak share] in
                        share?.actions?.dropWheel(why: "divider")
                    }, onPointerWarp: { [weak self] in
                        // Next turn, after this step's mouse post. The post and the wheel drop stay in this turn.
                        Task { @MainActor in self?.darken.warped() }
                    })
                }
            }
        }
        if let failure = controlFailure() {
            share.terminal?.revoke()
            return abort(failure)
        }

        if previous != nil || restoring != nil {
            await capture.stop(owned: capture.currentStream)
            if let failure = controlFailure() { return abort(failure) }
        }
        var path = server.compactPath(for: share.connection)
        while path == .probing {
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled, fitCurrent() else { return abort() }
            if let failure = controlFailure() { return abort(failure) }
            path = server.compactPath(for: share.connection)
        }
        let maxFPS = min(60, effectiveFPS)
        let ceiling = AwayVideoQuality.Target(bitrate: bitrate * maxFPS / 60, fps: maxFPS, scale: Double(captureScale))
        let target = server.configureAwayVideo(for: share.connection, ceiling: ceiling, compact: path == .relayed,
                                               scope: share.publication.generation)
        share.awayVideoTarget = target
        share.appliedAwayVideoTarget = target
        fps = target?.fps ?? (path == .relayed ? CompactQuality.fps : maxFPS)
        lastParameterSets = nil
        server.resetForNewStream()
        // Staging turned off during this start is not a refusal of the pick, which went straight to
        // the window before there was a stage. A prepare it canceled goes on in place inside the
        // placement. A capture that came up on the stage while its withdrawal was decided cannot go
        // live (delivery is suspended), so the start goes round once more: the placement runs that
        // withdrawal, with the token it took, and the window is captured where it comes home.
        while true {
            let placed = await placeApprovedWindowIfHeadless(window, share: share, current: fitCurrent)
            let usable: HeadlessPlacement
            if case .needsSuspendedRestore = placed {
                guard await withdrawOwnedStage(share) else { return abort() }
                usable = .inPlace
            } else {
                usable = placed
            }
            let filter: SCContentFilter
            let displayScale: CGFloat?
            let pointSize: CGSize
            switch usable {
            case .refused(let note):
                if fitCurrent() { notePreflight(note) }
                return abort()
            case .needsSuspendedRestore:
                return abort()
            case .inPlace:
                filter = SCContentFilter(desktopIndependentWindow: window)
                displayScale = Self.displayScale(of: filter)
                pointSize = share.frame.size
            case .staged(let placedFrame):
                applyPlacedFrame(placedFrame, to: share)
                filter = SCContentFilter(desktopIndependentWindow: window)
                displayScale = CaptureScale.virtualDisplay
                pointSize = placedFrame.size
            }
            let pixels = CaptureScale.windowSize(pointSize, knob: target.map { CGFloat($0.scale) } ?? captureScale,
                                                 displayScale: displayScale)
            do {
                try await startPipeline(source: share.source, filter: filter, sourceRect: nil, displayScale: displayScale,
                                        width: pixels.width, height: pixels.height,
                                        describe: "the approved window", title: Self.menuTitle(for: window),
                                        kind: .window, picture: .window, scopedGeneration: share.publication.generation,
                                        scopedTarget: target, scopedStillWanted: { stillWanted() && !share.backgroundPaused })
            } catch {
                guard scopedShare === share else { return abort() }
                if lockReading != .unlocked || !scopedRecipientIsCurrent(recipient) {
                    noteExactStop()
                    return abort()
                }
                if fitCurrent(), HeadlessWindowPolicy.startRepeatsInPlace(hold: headlessWithdrawalHold(generation: startup)) {
                    await capture.stop(owned: capture.currentStream)
                    guard fitCurrent() else { return abort() }
                    lastParameterSets = nil
                    server.resetForNewStream()
                    continue
                }
                if CaptureAccessProbe.isRefusal(error) { captureRefused() }
                let aborted = abort()
                if captureGate.verdict == .denied {
                    scopedWindowNote = keepConnectionOnAbort ? CaptureReadiness.denied.deviceNote : CaptureReadiness.denied.detail
                } else {
                    scopedWindowNote = "The Mac couldn’t get a picture from the selected window. Bring it to the front on the Mac, then try again."
                }
                return aborted
            }
            guard fitCurrent() else { return abort() }
            guard HeadlessWindowPolicy.startRepeatsInPlace(hold: headlessWithdrawalHold(generation: startup)) else { break }
            await capture.stop(owned: capture.currentStream)
            guard fitCurrent() else { return abort() }
            lastParameterSets = nil
            server.resetForNewStream()
        }
        // The hello may have landed while capture was starting. Decide panel routing with
        // the capability in effect for the first published list.
        let noAXWindows = pointer && match == nil
            && ScopedReveal.hasAXWindows(pid: share.process.processIdentifier) == false
        share.usesPanelPointer = pointer && !synthetic
            && ScopedAXActions.usesPanelPointer(process: share.process, window: match,
                                                noAXWindows: noAXWindows && scopedSwitchMode(share) == .live)
        if pointer, match == nil, !AXIsProcessTrusted() || !share.usesPanelPointer || !noAXWindows {
            controlNote = AXIsProcessTrusted()
                ? Self.unidentifiedScopedWindowNote
                : "Enable AppShare in System Settings › Privacy & Security › Accessibility to control this window."
        }
        // The first real sample is ready, but activation still depends on the exact window,
        // the same unlocked Mac, recipient and ticket. A capture stop revokes the generation here too.
        if let failure = controlFailure() { return abort(failure) }
        guard publication.activate(startup) else { return abort() }
        share.wasPublished = true
        headlessResumeSettled(share)
