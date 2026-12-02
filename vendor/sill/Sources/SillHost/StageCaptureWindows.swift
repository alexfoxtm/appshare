/// ScreenCaptureKit's app filter can conflate two processes with the same bundle identifier.
/// On that display, include the selected window and its confirmed attachments instead.
enum StageCaptureWindows: Equatable {
    struct Application {
        let pid: Int32
        let bundleID: String
    }

    struct Window {
        let id: UInt32
        let owner: Application
        let onStage: Bool
    }

    case application
    case windows(Set<UInt32>)

    static func mayEvictSameOwner(id: UInt32, selectedOnStage: Bool, independent: Set<UInt32>) -> Bool {
        selectedOnStage && independent.contains(id)
    }

    static func fencesInput(switchingToWindow: Bool, stageEnabled: Bool, exact: Bool) -> Bool {
        exact || (switchingToWindow && stageEnabled)
    }

    static func allowsDrag(from device: ObjectIdentifier, owner: ObjectIdentifier?, sameCapture: Bool) -> Bool {
        sameCapture && owner == device
    }

    static func mayAdoptTab(exact: Bool, sharedTabGroup: Bool) -> Bool {
        !exact || sharedTabGroup
    }

    static func mayPublish(sameAcquisition: Bool, samePlacement: Bool, liveDisplay: Bool,
                           liveSelectedOwner: Bool, boundCrop: Bool, installedStream: Bool) -> Bool {
        sameAcquisition && samePlacement && liveDisplay && liveSelectedOwner && boundCrop && installedStream
    }

    func allows(id: UInt32, pid: Int32, ownerPID: Int32, returningHome: UInt32?) -> Bool {
        guard pid == ownerPID, id != returningHome else { return false }
        switch self {
        case .application: return true
        case .windows(let ids): return ids.contains(id)
        }
    }

    static func hasDuplicate(owner: Application, applications: [Application]) -> Bool {
        !owner.bundleID.isEmpty && applications.contains {
            $0.pid != owner.pid && $0.bundleID.lowercased() == owner.bundleID.lowercased()
        }
    }

    init(selectedID: UInt32, owner: Application, applications: [Application], windows: [Window],
         returningHome: UInt32?, attached: (Set<UInt32>) -> Set<UInt32>) {
        if Self.hasDuplicate(owner: owner, applications: applications + windows.map(\.owner)) {
            let candidates = Set(windows.filter {
                $0.onStage && $0.owner.pid == owner.pid && $0.id != selectedID && $0.id != returningHome
            }.map(\.id))
            self = .windows(candidates.intersection(attached(candidates)).union([selectedID]))
        } else {
            self = .application
        }
    }
}

/// One button's downs refused by the stage. An up still releases the device's own drag, including
/// after a rejected repeat or a reconnect that transferred the drag to this device.
struct RejectedStageButtonDowns {
    private var devices: Set<ObjectIdentifier> = []

    mutating func rejected(_ device: ObjectIdentifier) { devices.insert(device) }
    mutating func clear(_ device: ObjectIdentifier) { devices.remove(device) }

    mutating func transfer(from device: ObjectIdentifier, to successor: ObjectIdentifier) {
        if devices.remove(device) != nil { devices.insert(successor) }
    }

    mutating func allowsUp(from device: ObjectIdentifier, owner: ObjectIdentifier?,
                           stageSuccessorOf: ((ObjectIdentifier) -> Bool)? = nil) -> Bool {
        let rejected = devices.remove(device) != nil
        if let stageSuccessorOf {
            guard let owner else { return false }
            return owner == device || stageSuccessorOf(owner)
        }
        return owner == device || !rejected
    }
}
