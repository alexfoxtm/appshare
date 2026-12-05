{
        guard current(), !share.backgroundPaused,
              virtualDesktopGrant == nil, virtualDesktopAttempt == nil else { return false }
        let ownedEpoch = streamCallbackEpoch
        let ownedStream = capture.currentStream
        // `provedAt`: the withdrawal count #453 read before the lookup that proved its window. One
        // decided and not finished at this point, in its waits or parked for this restart's own
        // placement, has crossed that proof too.
        let claimsAtProof = provedAt ?? headlessWithdrawalClaims
        let pendingAtProof = HeadlessWindowPolicy.withdrawalPending(
            restoreGeneration: headlessRestoreGeneration, shareGeneration: share.publication.generation)
            || headlessWithdrawalHold(generation: share.publication.generation) != .none
        let epoch = UUID()
        share.captureEpoch = epoch
        epochInstalled?(epoch)
        server.resetForNewStream()
        await capture.stop(owned: ownedStream)
        // #453 is the caller that passes the window it looked up. A withdrawal of its generation that
        // began during that drain is waited for, so the placement below finds the stage already gone
        // and does not spend this attempt on a restore that another one owns.
        let recoversCapture = recovering && captureWindow != nil
        let attemptCurrent = {
            current() && share.captureEpoch == epoch && !share.backgroundPaused
                && self.virtualDesktopGrant == nil && self.virtualDesktopAttempt == nil
        }
        if recoversCapture {
            _ = await awaitHeadlessWithdrawal(generation: share.publication.generation, current: attemptCurrent)
        }
        guard attemptCurrent() else {
            if scopedShare == nil, !switching { finishScopedCapture(epoch: ownedEpoch, stream: ownedStream) }
            return false
        }
        lastParameterSets = nil
        let target = share.awayVideoTarget
        if let target { fps = target.fps }
        var window = captureWindow ?? share.window
        let placed = await placeApprovedWindowIfHeadless(window, share: share, current: attemptCurrent)
        guard attemptCurrent() else { return false }
        var activateInstalled = false
        let usable: HeadlessPlacement
        if case .needsSuspendedRestore = placed {
            guard await withdrawOwnedStage(share) else { return false }
            activateInstalled = true
            usable = .inPlace
        } else {
            usable = placed
        }
        // The drain and the placement are over and so is any move. In place, #453 captures the window
        // where it is now: one a withdrawal sent home since the proof is looked up again, with its bounds.
        var inPlaceBounds = bounds
        if recoversCapture, case .inPlace = usable {
            if HeadlessWindowPolicy.withdrawalOverlapped(claimsAtProof: claimsAtProof, claimsNow: headlessWithdrawalClaims,
                                                        pendingAtProof: pendingAtProof) {
                guard let again = await reacquireRecoveredWindow(share, sampled: bounds, window: window,
                                                                 current: attemptCurrent) else { return false }
                window = again.window
                inPlaceBounds = again.bounds
            } else {
                // The approved window can move while delivery is suspended. Rebind picture and input
                // only if the live window still matches the exact ScreenCaptureKit lookup after the drain.
                guard attemptCurrent(),
                      HeadlessWindowPolicy.resumeBounds(live: share.liveBounds(), matching: window.frame) == bounds else { return false }
                if share.frame != bounds { applyPlacedFrame(bounds, to: share) }
            }
        }
        let activateDirectRefit = activateInstalled && !recovering
        if activateDirectRefit {
            scopedStarting = share.publication.generation
            scopedStartingEpoch = epoch
        }
        defer {
            let held = activateDirectRefit && scopedStarting == share.publication.generation
            let ended = scopedShare == nil
            let matches = share.captureEpoch == epoch
            if HeadlessWindowPolicy.retiresOwnedReservation(
                held: held, installed: epoch, liveReservation: scopedStartingEpoch, currentEpoch: share.captureEpoch) {
                scopedStarting = nil
                if scopedStartingEpoch == epoch { scopedStartingEpoch = nil }
            }
            if HeadlessWindowPolicy.retiresLocalCapture(reservationHeld: held && matches, shareEnded: ended, epochMatches: matches) {
                if streamCallbackEpoch == epoch {
                    finishScopedCapture(epoch: epoch, stream: capture.currentStream)
                } else {
                    finishScopedCapture(epoch: ownedEpoch, stream: ownedStream)
                }
            }
        }
        let recipient = share.publication.recipient
        func resumed() -> Bool {
            HeadlessWindowPolicy.suspendedRefitMayStart(
                shareCurrent: scopedShare === share,
                generationHeld: publication.contains(share.publication.generation),
                epochMatches: share.captureEpoch == epoch,
                recipientCurrent: connections[recipient] === share.connection && share.connection.state == .ready
                    && !revoked.contains(recipient) && sessionPaired(recipient),
                unlocked: lockReading == .unlocked && !shuttingDown && !share.backgroundPaused,
                captureAllowed: captureAllowed(),
                hasLiveBounds: share.liveBounds() != nil)
        }
        if recovering || activateInstalled {
            // Withdrawal has cleared the live grant. A direct refit is still the reserved generation.
            guard HeadlessWindowPolicy.recoveryMayStart(
                callerAllows: activateDirectRefit ? resumed() : current(),
                sameGeneration: publication.contains(share.publication.generation),
                epochMatches: share.captureEpoch == epoch) else { return false }
        } else {
            guard headlessEpochCurrent(share, epoch: epoch) else { return false }
        }
        let filter: SCContentFilter
        let displayScale: CGFloat?
        let pointSize: CGSize
        switch usable {
        case .refused(let note):
            // Capture is already stopped. A real refusal (asleep, off-console, no API, a failed
            // place) ends the share. "stopped" means a switch or teardown is already doing that.
            if !recovering, note != "stopped", headlessEpochCurrent(share, epoch: epoch),
               !share.backgroundPaused, !share.switchingSibling {
                stopScopedShare(reason: "headless.refused", windowSwitch: false,
                                preserveOnScreenLock: lockReading == .screenLocked)
            }
            return false
        case .needsSuspendedRestore:
            return false
        case .inPlace:
            filter = SCContentFilter(desktopIndependentWindow: window)
            displayScale = Self.displayScale(of: filter)
            pointSize = (activateInstalled ? share.liveBounds()?.size : nil) ?? inPlaceBounds.size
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
                                    describe: "the approved window", title: Self.menuTitle(for: share.window),
                                    kind: .window, picture: .window, scopedGeneration: share.publication.generation,
                                    scopedTarget: target, restartEpoch: epoch,
                                    scopedStillWanted: { [weak self] in self?.scopedShare === share && !share.backgroundPaused })
        } catch {
            if recovering {
                let cleanup = HeadlessWindowPolicy.failedAttemptCleanup(installed: epoch, current: share.captureEpoch)
                if let end = cleanup.endEpoch {
                    _ = publication.endCapture(end, generation: share.publication.generation, recoverable: true)
                }
                if CaptureAccessProbe.isRefusal(error) { captureRefused() }
                let failure = error as NSError
                if failure.domain == SCStreamErrorDomain,
                   !ScopedCaptureRecovery.permits(errorDomain: failure.domain, code: failure.code) {
                    scopedCaptureRecovery = nil
                }
            } else if scopedShare === share, share.captureEpoch == epoch, !share.backgroundPaused {
                if share.liveBounds() == nil { await scopedWindowDisappeared(share) }
                else {
                    let reading = lockReading
                    let recovery = DarkenPolicy.captureRecovery(locked: reading.locked,
                                                               screenLocked: reading == .screenLocked,
                                                               recipientCurrent: true,
                                                               trigger: "capture.restartFailed",
                                                               keepsWaitingSession: false)
                    stopScopedShare(reason: recovery.reason, windowSwitch: false,
                                    preserveOnScreenLock: recovery.preserveOnScreenLock)
                }
            } else if scopedShare === share, share.backgroundPaused, share.captureEpoch == nil {
                let pausedStream = streamCallbackEpoch == epoch ? capture.currentStream : ownedStream
                await capture.stop(owned: pausedStream)
            } else if scopedShare == nil, !switching, virtualDesktopGrant == nil, virtualDesktopAttempt == nil {
                if streamCallbackEpoch == epoch {
                    finishScopedCapture(epoch: epoch, stream: capture.currentStream)
                } else {
                    finishScopedCapture(epoch: ownedEpoch, stream: ownedStream)
                }
            }
            return false
        }
        guard (activateDirectRefit ? resumed() : current()), share.captureEpoch == epoch else { return false }
        // A recovery caller checks the replacement bounds before reactivating delivery itself.
        if activateDirectRefit {
            guard HeadlessWindowPolicy.mayActivateInstalled(
                restarted: true, epochMatches: share.captureEpoch == epoch,
                consent: resumed(), frameReady: capture.hasCompleteFrame),
                  publication.activateCapture(epoch, generation: share.publication.generation) else { return false }
            headlessResumeSettled(share)
        }
