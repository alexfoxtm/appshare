{
        let generation = share.publication.generation
        let fingerprint = routes[share.publication.recipient]?.fingerprint
        func consent() -> Bool {
            lockReading == .unlocked && !shuttingDown && !switching
                && !share.backgroundPaused && share.connection.state == .ready
        }
        func held() -> Bool { scopedShare === share && publication.contains(generation) }
        guard held(), consent(), let owner = claimHeadlessRestore(generation: generation) else {
            if let claimed { parkHeadlessWithdrawal(claimed) }
            return
        }
        defer { releaseHeadlessRestore(owner) }
        var claim = claimed
        while true {
            if claim == nil {
                switch headlessWithdrawalHold(generation: generation) {
                case .running: return                       // its holder restarts
                case .parked: claim = claimHeadlessWithdrawal(generation: generation)
                case .none: break
                }
            }
            if let mine = claim {
                claim = nil
                let released = await runHeadlessWithdrawal(mine, share: share, cause: cause)
                guard HeadlessWindowPolicy.mayResumeInPlace(
                    shareCurrent: scopedShare === share, generationHeld: publication.contains(generation),
                    consent: consent(), displayReleased: released) else { return }
            }
            guard headlessResumeOwed == generation, held(), consent() else { return }
            if HeadlessWindowPolicy.recoveryOwnsRestart(recoveryGeneration: scopedCaptureRecovery, shareGeneration: generation) {
                return
            }
            // A foreground asked for this restart. What a foreground reads is read here, with every
            // withdrawal of this turn returned: the exact window still listed on screen, and its frame.
            if headlessForegroundOwed == generation {
                guard let bounds = HeadlessWindowPolicy.resumeBounds(live: share.liveBounds()) else {
                    stopScopedShare(reason: "resume.windowBounds", windowSwitch: false)
                    return
                }
                // Home: the frame is read as any foreground reads it. Still staged: the placement binds it.
                if !(headlessOwnedStage || headlessDisplayIsOurs()) { applyPlacedFrame(bounds, to: share) }
            }
            share.refitting = true
            scopedStarting = generation
            scopedStartingEpoch = nil
            let retiringEpoch = streamCallbackEpoch
            let retiringStream = capture.currentStream
            var installed: UUID?
            func retireReservation() {
                let reserved = scopedStarting == generation
                let ended = scopedShare == nil
                let matches = installed.map { share.captureEpoch == $0 } ?? false
                if HeadlessWindowPolicy.retiresOwnedReservation(
                    held: reserved, installed: installed, liveReservation: scopedStartingEpoch, currentEpoch: share.captureEpoch) {
                    scopedStarting = nil
                    if scopedStartingEpoch == installed { scopedStartingEpoch = nil }
                }
                if HeadlessWindowPolicy.retiresLocalCapture(reservationHeld: reserved && matches, shareEnded: ended, epochMatches: matches) {
                    if let installed, streamCallbackEpoch == installed {
                        finishScopedCapture(epoch: installed, stream: capture.currentStream)
                    } else {
                        finishScopedCapture(epoch: retiringEpoch, stream: retiringStream)
                    }
                }
            }
            let restarted = await restartScopedCapture(for: share, bounds: share.frame, recovering: true, current: {
                self.scopedShare === share && self.publication.contains(share.publication.generation) && consent()
                    && !Task.isCancelled
            }, epochInstalled: {
                installed = $0
                if self.scopedStarting == generation { self.scopedStartingEpoch = $0 }
            })
            share.refitting = false
            let boundsMatch = share.liveBounds() == share.frame
            let recipientCurrent = fingerprint.map {
                scopedRecipientIsCurrent(.init(connection: share.connection, fingerprint: $0,
                                               label: deviceName(share.connection)))
            } ?? false
            if let installed,
               HeadlessWindowPolicy.mayActivateInstalled(
                restarted: restarted, epochMatches: share.captureEpoch == installed,
                consent: held() && consent() && !Task.isCancelled && recipientCurrent && captureAllowed(),
                frameReady: capture.hasCompleteFrame, boundsMatch: boundsMatch),
               publication.activateCapture(installed, generation: generation) {
                headlessResumeSettled(share)
                sendScopedCatalog()
                if let encoder { capture.recoverKeyframe(using: encoder) }
                retireReservation()
                return
            }
            // Not live. Staging turned on and off again during that restart leaves a withdrawal of the
            // display it made: this restore's next turn. So does a pause and a return that both crossed
            // it, or a foreground restart that took the epoch for a grant that was no longer live.
