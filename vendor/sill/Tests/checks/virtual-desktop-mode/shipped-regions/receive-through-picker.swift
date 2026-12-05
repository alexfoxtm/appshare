{
        let c = client.connection
        c.receive(minimumIncompleteLength: StreamMessage.headerLength, maximumLength: StreamMessage.headerLength) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            guard let data, let header = StreamMessage.parseHeader(data) else {
                // EOF or a read error: the client closed (or was killed). Nothing else would notice
                // while no frames are being sent, so cancel here; the state handler prints and forgets it.
                if isComplete || error != nil { c.cancel() }
                return
            }
            client.lastHeardAt = Date().timeIntervalSince1970
            if self.clients[ObjectIdentifier(c)] === client { self.heard(ObjectIdentifier(c)) }
            // A header can announce up to 4 GiB and the read below would wait for all of it. No
            // client message comes near a megabyte, so a bigger one is a broken or hostile peer.
            let uploadWindow = header.kind == .fileTransfer ? client.uploadWindow : nil
            let id = ObjectIdentifier(c)
            let headerGrant = header.kind == .fileTransfer ? self.withUploadGrant(for: id, at: nil) { $0 } : nil
            let limit = header.kind == .scopedFieldEdit ? ScopedFieldEdit.maxPayloadBytes
                : header.kind == .inlineFieldEdit ? InlineFieldEdit.maxPayloadBytes
                : header.kind == .windowPicker ? WindowPickerMessage.maxPayloadBytes
                : header.kind == .scopedAudioListen ? ScopedAudioListen.maxPayloadBytes
                : header.kind == .sessionThumbnailPreference ? SessionThumbnailPreference.maxBytes
                : header.kind == .sessionCheck ? SessionCheck.maxBytes
                : header.kind == .scopedDividerDrag ? ScopedDividerDrag.maxPayloadBytes
                : header.kind == .screenSignIn ? ScreenSignIn.maxDevicePayloadBytes
                : header.kind == .fileTransfer ? max(FileTransfer.maxDevicePayloadBytes, FileTransfer.chunkHeaderBytes + (uploadWindow?.bytes ?? 0))
                : header.kind == .viewerMode ? 256
                : header.kind == .terminalSession ? MacTerminal.maxPayloadBytes : StreamMessage.maxClientPayload
            if header.payloadLength > limit {
                print("Closing \(c.endpoint): it announced a \(header.payloadLength)-byte message (the limit is \(limit) bytes).")
                c.cancel()
                return
            }
            let deliver = { (payload: Data) in
                // The lock's reading as this message arrived (LockPolicy): the coordinator judges it by the
                // more restrictive of this and the reading when it handles it.
                let lockAtArrival = self.lockGate.snapshot
                let arrived = lockAtArrival.reading
                if header.kind == .fileTransfer {
                    if payload.first == UploadWire.Op.chunk.rawValue {
                        client.uploadWindow = nil
                    } else if payload.count > FileTransfer.maxDevicePayloadBytes {
                        c.cancel()
                        return
                    }
                }
                if client.revoked {
                    // The Mac no longer serves it (`closeSessions`): until its connection closes, only a
                    // key's or a button's up goes on, which the coordinator posts only if it lets go of
                    // something this device holds down (RevokedInput). No pong, no stats line, no
                    // pointer handed to it; the rest of its input is counted (`in.revoked`).
                    if header.kind == .input, let event = Wire.decode(InputEvent.self, from: payload), RevokedInput.mayLetGo(event) {
                        self.onMessage?(StreamMessage(kind: header.kind, timestamp: header.timestamp, isKeyframe: header.isKeyframe, payload: payload), c, lockAtArrival)
                    } else if header.kind == .input || header.kind == .gesture {
                        Stats.shared.bump("in.revoked")
                    }
                    self.receiveLoop(client)
                    return
                }
                if header.kind == .goodbye,
                   (client.fileSend || client.macTerminal || client.fileReceive == FileTransfer.generation
                    || (self.scopedPublication != nil && client.route.encrypted && client.route.fingerprint != nil)),
                   payload.count <= 1024,
                   let goodbye = Wire.decode(Goodbye.self, from: payload) {
                    switch goodbye.reason {
                    case "disconnect", "background":
                        if goodbye.reason == "disconnect" {
                            if self.scopedPublication != nil, client.route.encrypted, client.route.fingerprint != nil,
                               !client.evicted, self.clients[ObjectIdentifier(c)] === client {
                                self.explicitDisconnects.withLock { _ = $0.insert(ObjectIdentifier(c)) }
                            }
                            client.viewerDisconnected = true
                        }
                        let ended = client.viewerForeground.withLock { stamp in
                            let previous = stamp
                            stamp = nil
                            return previous
                        }
                        if client.fileSend, let ended { self.onUploadForegroundEnded?(c, ended) }
                        if let selected = client.viewerModes?.selected, selected.mode == .mirror {
                            self.scopedPublication?.revoke(selected.id)
                            self.onViewerMirrorBackground?(c, selected)
                        }
                    case "foreground" where !client.viewerDisconnected:
                        client.viewerForeground.withLock { if $0 == nil { $0 = UUID() } }
                    default:
                        break
                    }
                }
                if header.kind == .fileTransfer, let op = payload.first, op >= UploadWire.Op.offer.rawValue {
                    defer { self.receiveLoop(client) }
                    guard client.fileSend, let grant = headerGrant, self.uploadGrant(for: id, at: lockAtArrival) == grant,
                          !client.evicted, self.clients[id] === client,
                          arrived == .unlocked, !client.backgroundPaused, !client.viewerDisconnected,
                          let foreground = UploadForeground(client.viewerForeground), let callback = self.onUpload,
                          let frame = UploadWire.Frame.parse(payload, fromDevice: true) else { return }
                    if case .chunk(let chunk) = frame {
                        guard let window = uploadWindow, window.grant == grant.id, window.lock == lockAtArrival,
                              window.foreground == foreground.stamp, chunk.id == window.id, chunk.offset == window.offset,
                              chunk.data.count <= window.bytes else { return }
                    }
                    if case .offer(let offer) = frame {
                        guard grant.admits(offer) else { return }
                        let now = ProcessInfo.processInfo.systemUptime
                        client.uploadOffers.removeAll { $0 <= now - 1 }
                        guard client.uploadOffers.count < 2 else {
                            if now - client.lastRateReply >= 1 {
                                client.lastRateReply = now
                                self.replyUpload(.cancel(.init(id: frame.id, reason: "rateLimited")), to: c, grant: grant.id, lock: lockAtArrival, foreground: foreground)
                            }
                            return
                        }
                        client.uploadOffers.append(now)
                    }
                    let slots = client.uploadSlots
                    if slots.wait(timeout: .now()) == .success {
                        callback(frame, c, grant.id, lockAtArrival, foreground, { slots.signal() })
                    } else if client.uploadOverflow.wait(timeout: .now()) == .success {
                        callback(.cancel(.init(id: frame.id, reason: "busy")), c, grant.id, lockAtArrival, foreground,
                                 { client.uploadOverflow.signal() })
                    }
                    return
                }
                if header.kind == .fileTransfer && payload.count > FileTransfer.maxDevicePayloadBytes {
                    self.receiveLoop(client); return
                }
                if header.kind == .viewerMode {
                    guard let modes = client.viewerModes, !client.evicted, self.clients[id] === client,
                          arrived == .unlocked, let foreground = client.pickerForeground(),
                          let request = ViewerModeRequest.parse(payload), let handle = self.onViewerMode else {
                        self.receiveLoop(client)
                        return
                    }
                    // Retire the previous mode before reading this socket's next picker or PTY command.
                    let resume = DispatchWorkItem {
                        guard self.clients[id] === client, c.state == .ready else { return }
                        self.receiveLoop(client)
                    }
                    handle(request, modes, c, lockAtArrival, foreground, { self.queue.async(execute: resume) })
                    return
                }
                if header.kind == .terminalSession {
                    let modes = client.viewerModes
                    let selection = modes?.selected
                    guard self.terminalClientIsCurrent(client), !client.backgroundPaused,
                          modes == nil || (selection?.mode == .terminal && selection?.lockRevision == lockAtArrival.revision && modes?.activeMode == .terminal),
                          arrived == .unlocked, self.clients[ObjectIdentifier(c)] === client,
                          let frame = MacTerminal.Frame.decode(payload, from: .viewer),
                          frame.command != .detach || client.macTerminalResume,
                          !frame.command.requiresPersistence || client.macTerminalPersistence,
                          let callback = self.onMacTerminalFrame else {
                        self.receiveLoop(client)
                        return
                    }
                    let foreground = client.viewerForeground
                    guard let stamp = foreground.withLock({ $0 }) else {
                        self.receiveLoop(client)
                        return
                    }
                    // Read the next message only after this terminal operation is handled. This
                    // bounds and orders each peer's input without delaying other connections.
                    let resumeQueue = self.queue
                    let resumeRead = DispatchWorkItem {
                        guard client.connection.state == .ready,
                              self.clients[ObjectIdentifier(client.connection)] === client else { return }
                        self.receiveLoop(client)
                    }
                    callback(frame, c, lockAtArrival, {
                        foreground.withLock { $0 == stamp } && modes?.selected == selection
                    }, {
                        resumeQueue.async(execute: resumeRead)
                    })
                    return
                }
                if header.kind == .viewerCredit {
                    if payload.count == 8, !client.evicted, client.credit != nil {
                        let offset = payload.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
                        let now = Date().timeIntervalSince1970
                        let allowance = client.awayVideo?.trialDrainAllowance(uptime: ProcessInfo.processInfo.systemUptime) ?? 0
                        if client.credit?.staleVideo(now: now, allowance: allowance) == true {
                            self.requireFreshPicture(client)
                        }
                        let confirming = client.credit?.confirmed == false
                        if client.credit?.acknowledge(offset, now: now) == true {
                            if confirming { self.scheduleMeasuredIdleCatalog(for: client) }
                            if client.awayVideo != nil, let credit = client.credit {
                                client.awayVideo?.observeAcked(credit.justAcked, now: now)
                                self.observeKeyframeDelivery(client, credit: credit, now: now)
                                // A trial's verdict and an armed trial's start follow the acknowledgements,
                                // not the one-second sample.
                                self.updateAwayProbe(client, now: now)
                                self.startArmedAwayProbe(client, now: now)
                            }
                            self.drainCreditFrames(for: client, now: now)
                            if !client.backgroundPaused, !self.lockGate.locked,
                               self.requestRecovery(for: client, backlog: self.backlog(of: client, now: now), now: now) {
                                self.onKeyframeNeeded?()
                            }
                            self.drainBulk(for: client)
                            self.drainFileTransfers(for: client, now: now)
                        }
                    }
                    self.receiveLoop(client)
                    return
                }
                if self.scopedPublication == nil, header.kind == .goodbye,
                   client.route.fingerprint != nil, client.route.encrypted, !client.evicted,
                   payload.count <= 1024, Wire.decode(Goodbye.self, from: payload)?.reason == "disconnect" {
                    let id = ObjectIdentifier(c)
                    if self.clients[id] === client { self.explicitDisconnects.withLock { _ = $0.insert(id) } }
                }
                if let publication = self.scopedPublication,
                   header.kind != .ping, header.kind != .clientStats, header.kind != .hello,
                   header.kind != .pairingWanted {
                    let id = ObjectIdentifier(c)
                    if header.kind == .selectSource {
                        if !arrived.locked, client.route.fingerprint != nil, let grant = publication.grant,
                           grant.recipient == id, payload.count <= 512 {
                            self.onScopedGrantMessage?(StreamMessage(kind: header.kind, timestamp: header.timestamp,
                                                          isKeyframe: header.isKeyframe, payload: payload), c, lockAtArrival, grant.generation)
                        }
                    } else if header.kind == .windowPicker || header.kind == .viewport {
                        // AppShare's device-side pick, and a device's usable area for the shared window's fit
                        // (`Viewport.fitSharedWindow`, waiting or active): only a pinned session, never while
                        // locked; the coordinator checks pairing, the advertisement and the Mac's consent.
                        if client.route.fingerprint != nil, !arrived.locked {
                            let message = StreamMessage(kind: header.kind, timestamp: header.timestamp,
                                                        isKeyframe: header.isKeyframe, payload: payload)
                            if header.kind == .windowPicker || client.viewerModes != nil, let onScopedPicker = self.onScopedPicker {
                                if let modes = client.viewerModes {
                                    if let foreground = client.pickerForeground(), let selected = modes.selected, selected.lockRevision == lockAtArrival.revision {
                                        let permitted = header.kind == .viewport ? modes.activeMode == .windows :
                                            WindowPickerMessage.parse(payload).map { modes.permitsPicker($0.action, under: selected) } == true
                                        if permitted { onScopedPicker(message, c, lockAtArrival, selected, foreground) }
                                    }
                                } else {
                                    onScopedPicker(message, c, lockAtArrival, nil, client.pickerForeground())
                                }
                            } else {
                                self.onMessage?(message, c, lockAtArrival)
                            }
                        }
                    }