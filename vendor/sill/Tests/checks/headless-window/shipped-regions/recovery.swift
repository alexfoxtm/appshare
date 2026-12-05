{
        let note = hardwareReturn == nil ? "The Mac’s screen capture stopped. Reconnecting the shared window…"
            : "The Mac’s hardware encoder is back. Reconnecting the shared window…"
        let lock = lockGate.snapshot
        let epoch = grantEpoch
        let id = share.publication.recipient
        guard let fingerprint = routes[id]?.fingerprint else {
            stopScopedShare(reason: "capture.restartRecipient", windowSwitch: false)
            return nil
        }
        let recipient = ScopedRecipientChoice(connection: share.connection, fingerprint: fingerprint,
                                              label: deviceName(share.connection))
        scopedCaptureRecovery = share.publication.generation
        share.refitting = true
        share.divider?.abortStroke()
        share.actions?.releaseWheel(why: "capture")
        share.actions?.endStroke()
        share.terminal?.invalidateInput()
        share.actions?.fieldEditor?.clear()
        share.actions?.inlineEditor?.revoke()
        microphone?.fence()
        audioFollow()
        return Task { @MainActor [weak self, weak share] in
            guard let self, let share else { return }
            defer {
                if self.scopedCaptureRecovery == share.publication.generation { self.scopedCaptureRecovery = nil }
                if let hardwareReturn, self.scopedHardwareReturn?.attempt == hardwareReturn, !Task.isCancelled {
                    self.scopedHardwareReturn = nil
                }
            }
            guard self.scopedShare === share,
                  self.scopedCaptureRecovery == share.publication.generation else { return }
            let current = {
                !Task.isCancelled && self.scopedShare === share && self.grantEpoch == epoch
                    && self.virtualDesktopGrant == nil && self.virtualDesktopAttempt == nil
                    && self.scopedCaptureRecovery == share.publication.generation
                    && self.publication.contains(share.publication.generation)
                    && self.lockGate.snapshot == lock && lock.reading == .unlocked && !self.shuttingDown
                    && !self.switching && !share.backgroundPaused && !share.switchingSibling
                    && self.scopedRecipientIsCurrent(recipient) && self.captureAllowed()
            }
            // A voluntary return canceled by backgrounding does not spend the loss-recovery budget.
            var retries = hardwareReturn == nil
                ? self.scopedCaptureRetryPolicy[share.publication.generation] ?? ScopedCaptureRecovery()
                : ScopedCaptureRecovery()
            guard self.virtualDesktopGrant == nil, self.virtualDesktopAttempt == nil else { return }
            let retiring = self.capture.currentStream
            var recoveryEpoch = self.streamCallbackEpoch
            var recoveryStream = retiring
            await self.capture.stop(owned: retiring)
            while let delay = retries.nextDelay(current: current()) {
                if hardwareReturn == nil { self.scopedCaptureRetryPolicy[share.publication.generation] = retries }
                try? await Task.sleep(for: .seconds(delay))
                guard current() else { break }
                guard await self.awaitHeadlessWithdrawal(generation: share.publication.generation, current: current) else { break }
                // During a capture loss the watch is paused. The current bounds are a candidate for
                // the exact-window lookup below. A voluntary encoder return keeps its bound frame.
                let requiredFrame = hardwareReturn == nil ? nil : share.frame
                guard let bounds = HeadlessWindowPolicy.resumeBounds(live: share.liveBounds(), matching: requiredFrame) else { break }
                // No wait since the withdrawal wait above: a withdrawal taken from here on crossed the
                // lookup that proves the window, whether or not it moved it.
                var provedAt = self.headlessWithdrawalClaims
                let (content, _) = await self.lookupPickerContent(timeout: CaptureAccessGate.probeTimeout, wanted: current)
                guard current(), let window = content?.windows.first(where: {
                    $0.windowID == share.window.windowID && $0.owningApplication?.processID == share.process.processIdentifier
                        && $0.isOnScreen && $0.frame == bounds
                }) else { continue }
                // Drain the stopped capture before preparing the same authorization again. No
                // callback from that stream can withdraw the replacement's publication.
                await self.capture.stop(owned: retiring)
                guard await self.awaitHeadlessWithdrawal(generation: share.publication.generation, current: current) else { break }
                guard current() else { break }
                guard let live = HeadlessWindowPolicy.resumeBounds(live: share.liveBounds()) else { break }
                var restartBounds = bounds
                var restartWindow = window
                if HeadlessWindowPolicy.sampleCrossedWithdrawal(sampled: bounds, live: live) {
                    if live != share.frame {
                        // Independent movement invalidates this lookup. Spend the next loss retry
                        // on a fresh exact lookup, with delivery still suspended.
                        if hardwareReturn == nil, self.headlessWithdrawalClaims == provedAt { continue }
                        break
                    }
                    provedAt = self.headlessWithdrawalClaims
                    let (again, _) = await self.lookupPickerContent(timeout: CaptureAccessGate.probeTimeout, wanted: current)
                    guard current(), let fresh = again?.windows.first(where: {
                        $0.windowID == share.window.windowID && $0.owningApplication?.processID == share.process.processIdentifier
                            && $0.isOnScreen && $0.frame == live
                    }) else { continue }
                    restartBounds = live
                    restartWindow = fresh
                }
                guard current(), let beforeRestart = HeadlessWindowPolicy.resumeBounds(live: share.liveBounds()) else { break }
                if beforeRestart != restartBounds {
                    if hardwareReturn == nil, self.headlessWithdrawalClaims == provedAt { continue }
                    break
                }
                self.scopedStarting = share.publication.generation
                self.scopedWindowNote = note
                self.sessionLog.notice("capture.retry win=\(share.window.windowID, privacy: .public)")
                var installed: UUID?
                let restarted = await self.restartScopedCapture(for: share, bounds: restartBounds, recovering: true,
                                                                captureWindow: restartWindow, provedAt: provedAt,
                                                                current: current, epochInstalled: {
                    installed = $0
                    if self.scopedStarting == share.publication.generation { self.scopedStartingEpoch = $0 }
                })
                if let installed, self.streamCallbackEpoch == installed {
                    recoveryEpoch = installed
                    recoveryStream = self.capture.currentStream
                }
                if HeadlessWindowPolicy.retiresOwnedReservation(
                    held: self.scopedStarting == share.publication.generation,
                    installed: installed, liveReservation: self.scopedStartingEpoch, currentEpoch: share.captureEpoch) {
                    self.scopedStarting = nil
                    if self.scopedStartingEpoch == installed { self.scopedStartingEpoch = nil }
                }
                guard current() else { break }
                let boundsMatch = share.liveBounds() == share.frame
                if let installed, HeadlessWindowPolicy.mayActivateInstalled(
                    restarted: restarted, epochMatches: share.captureEpoch == installed,
                    consent: current(), frameReady: self.capture.hasCompleteFrame, boundsMatch: boundsMatch),
                   self.publication.activateCapture(installed, generation: share.publication.generation) {
                    retries.recovered(now: ProcessInfo.processInfo.systemUptime)
                    if hardwareReturn == nil { self.scopedCaptureRetryPolicy[share.publication.generation] = retries }
                    let restoreForegroundInput = resumedFromBackground || self.headlessForegroundOwed == share.publication.generation
                    self.headlessResumeSettled(share, microphone: false)   // the microphone starts below
