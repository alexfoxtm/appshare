import Foundation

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

/// Admits ordinary actions across a stage-related source switch. An action arriving on
/// either side of the first startup await belongs to that side of the switch.
struct StageActionFence: Equatable, Sendable {
    private var revision = UUID()
    private(set) var pending = false

    mutating func begin() {
        revision = UUID()
        pending = true
    }

    mutating func finish() { pending = false }

    func admits(_ arrival: Self?) -> Bool { !pending && (arrival == nil || arrival == self) }

    /// An unrelated button may stay held across the switch. Its old owner's up is still due.
    func ownsUnreplacedPress(pressed: Self, released: Self) -> Bool {
        !admits(pressed) && (pressed == released || (released.pending && released.revision == revision))
    }

    static func frontMatches(id: UInt32, pid: Int32, front: (id: UInt32, pid: Int32)?) -> Bool {
        front?.id == id && front?.pid == pid
    }

    static func exactAction(published: Bool, exactElement: Bool, targetInFront: Bool) -> Bool {
        published && exactElement && targetInFront
    }
}

/// One button's refused downs and capture-retired presses. A retired press still owes an
/// up even though the host has let go at the pointer. Do not let that up end a newer drag.
struct RejectedStageButtonDowns {
    private var devices: Set<ObjectIdentifier> = []
    private var retired: Set<ObjectIdentifier> = []

    var hasPendingPresses: Bool { !devices.isEmpty || !retired.isEmpty }

    mutating func rejected(_ device: ObjectIdentifier) { devices.insert(device) }
    mutating func retireCapturePress(owner: ObjectIdentifier?, capture: UUID?) -> Bool {
        guard let owner, capture != nil else { return false }
        retired.insert(owner)
        return true
    }

    mutating func clear(_ device: ObjectIdentifier) {
        devices.remove(device)
        retired.remove(device)
    }

    mutating func transfer(from device: ObjectIdentifier, to successor: ObjectIdentifier) {
        if devices.remove(device) != nil { devices.insert(successor) }
        if retired.remove(device) != nil { retired.insert(successor) }
    }

    func awaitsRetiredUp(from device: ObjectIdentifier, successorOf: ((ObjectIdentifier) -> Bool)?) -> Bool {
        retired.contains(device) || retired.contains { successorOf?($0) == true }
    }

    func awaitsUp(from device: ObjectIdentifier, successorOf: ((ObjectIdentifier) -> Bool)?) -> Bool {
        awaitsRetiredUp(from: device, successorOf: successorOf)
            || devices.contains(device) || devices.contains { successorOf?($0) == true }
    }

    mutating func discardUp(from device: ObjectIdentifier, successorOf: ((ObjectIdentifier) -> Bool)?) {
        _ = consumeRetiredUp(from: device, successorOf: successorOf)
        _ = consumeRejectedUp(from: device, successorOf: successorOf)
    }

    private mutating func consumeRejectedUp(from device: ObjectIdentifier, successorOf: ((ObjectIdentifier) -> Bool)?) -> Bool {
        let direct = devices.remove(device) != nil
        guard let old = devices.first(where: { successorOf?($0) == true }) else { return direct }
        devices.remove(old)
        return true
    }

    private mutating func consumeRetiredUp(from device: ObjectIdentifier, successorOf: ((ObjectIdentifier) -> Bool)?) -> Bool {
        guard let old = retired.first(where: { $0 == device || successorOf?($0) == true }) else { return false }
        retired.remove(old)
        return true
    }

    mutating func allowsUp(from device: ObjectIdentifier, owner: ObjectIdentifier?, ownerOnly: Bool = false,
                           stageSuccessorOf: ((ObjectIdentifier) -> Bool)? = nil) -> Bool {
        let retiredUp = consumeRetiredUp(from: device, successorOf: stageSuccessorOf)
        let rejected = consumeRejectedUp(from: device, successorOf: stageSuccessorOf)
        if retiredUp { return false }
        if ownerOnly || !retired.isEmpty {
            guard let owner else { return false }
            return owner == device || stageSuccessorOf?(owner) == true
        }
        return owner == device || !rejected
    }
}
