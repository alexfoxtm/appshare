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

    func allows(id: UInt32, pid: Int32, ownerPID: Int32, returningHome: UInt32?) -> Bool {
        guard pid == ownerPID, id != returningHome else { return false }
        switch self {
        case .application: return true
        case .windows(let ids): return ids.contains(id)
        }
    }

    init(selectedID: UInt32, owner: Application, applications: [Application], windows: [Window],
         returningHome: UInt32?, attached: (Set<UInt32>) -> Set<UInt32>) {
        let duplicate = !owner.bundleID.isEmpty && (applications + windows.map(\.owner)).contains {
            $0.pid != owner.pid && $0.bundleID.lowercased() == owner.bundleID.lowercased()
        }
        if duplicate {
            let candidates = Set(windows.filter {
                $0.onStage && $0.owner.pid == owner.pid && $0.id != selectedID && $0.id != returningHome
            }.map(\.id))
            self = .windows(candidates.intersection(attached(candidates)).union([selectedID]))
        } else {
            self = .application
        }
    }
}
